#!/usr/bin/env bash
#
# dependabot-sync.sh — brings every file that repeats a pinned version into step with the manifests Dependabot edits
# (ADR 0041, WS-SEC-016, WS-AI-009). Dependabot changes one manifest; the kit repeats some versions elsewhere on
# purpose (the reviewed MCP lock, the AI-BOM, the tools lock), and the suites fail until those agree:
#   npm  files/home/.local/lib/ws-npm/<name>/package*.json → files/mcp-servers.lock.json (version, integrity, the
#        prerelease flag) and docs/governance/AI-BOM.md, through bump-pinned.sh <name> without a version
#   pip  files/home/.local/lib/ws-py/<tool>/requirements.in → the version column of that tool's ws-tools.lock row
# CI's own Python tools (.github/requirements/<tool>) are not repeated anywhere: the SBOM and the staleness report read
# their requirements.in. Only files are read and written: no package is downloaded, installed or run, so a hostile
# release cannot run code here. A prerelease without its prereleaseReason still fails (bump-pinned.sh): a person
# writes the reason.
#
# Usage: bash .github/scripts/dependabot-sync.sh                 sync this checkout and show what changed
#        bash .github/scripts/dependabot-sync.sh --check         exit 1 if a companion file is out of step (writes
#                                                                nothing to this checkout)
#        bash .github/scripts/dependabot-sync.sh --only-manifests <base>
#                                                                exit 1 if HEAD changed anything since <base> other
#                                                                than the manifests Dependabot owns
#        bash .github/scripts/dependabot-sync.sh --commit <branch> <expected-head-sha>
#                                                                commit the changed companion files to <branch> with
#                                                                the GitHub API (GH_TOKEN, GITHUB_REPOSITORY): one
#                                                                commit, signed by GitHub, refused if the branch moved
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
die() { echo "✖ $*" >&2; exit 1; }

# What a Dependabot PR of the npm and pip ecosystems may change (.github/dependabot.yml), and what the sync may write.
MANIFESTS='^(files/home/\.local/lib/ws-npm/[a-z0-9._-]+/package(-lock)?\.json|files/home/\.local/lib/ws-py/[a-z0-9._-]+/requirements\.(in|txt)|\.github/requirements/[a-z0-9._-]+/requirements\.(in|txt))$'
FILES=(files/mcp-servers.lock.json docs/governance/AI-BOM.md files/home/.local/lib/ws-tools.lock)
COMPANIONS='^(files/mcp-servers\.lock\.json|docs/governance/AI-BOM\.md|files/home/\.local/lib/ws-tools\.lock)$'

sync() {   # sync <root> — rewrites the companion files of <root> in place
  local r="$1" d n
  command -v jq >/dev/null || die "jq is missing"
  # npm: every folder an entry of the MCP lock installs from (a folder no entry names is not repeated anywhere).
  for d in "$r"/files/home/.local/lib/ws-npm/*/; do
    n="$(basename "$d")"
    jq -e --arg n "$n" '[(.servers, .tools)[] | select(.npm == $n)] | length > 0' "$r/files/mcp-servers.lock.json" \
      >/dev/null || continue
    BUMP_NO_TESTS=1 bash "$r/.github/scripts/bump-pinned.sh" "$n" >/dev/null || die "bump-pinned.sh $n failed"
  done
  # pip: the version column of each pypi row of ws-tools.lock, from the tool's requirements.in.
  python3 -I - "$r/files/home/.local/lib" <<'EOF' || die "the ws-tools.lock pypi rows could not be synced"
import pathlib, re, sys

lib = pathlib.Path(sys.argv[1])
lock = lib / "ws-tools.lock"
out = []
for line in lock.read_text(encoding="utf-8").splitlines(keepends=True):
    f = line.split()
    if line.lstrip().startswith("#") or len(f) < 4 or not f[2].startswith("pypi:"):
        out.append(line)
        continue
    req, pkg = lib / pathlib.Path(f[3]).parent / "requirements.in", f[2][5:]
    pins = [m.group(2) for m in (re.match(rf"^\s*{re.escape(pkg)}(\[[^\]]*\])?\s*==\s*([^\s;#]+)", x, re.IGNORECASE)
                                 for x in req.read_text(encoding="utf-8").splitlines()) if m]
    if len(pins) != 1:
        sys.exit(f"{req}: expected one exact pin of {pkg}, found {len(pins)}")
    m = re.match(r"^(\S+\s+)(\S+)(\s+)", line)
    # The new version in place of the old one, the next column kept where it was while there is room.
    pad = max(1, len(m.group(3)) - (len(pins[0]) - len(m.group(2))))
    out.append(m.group(1) + pins[0] + " " * pad + line[m.end():])
lock.write_text("".join(out), encoding="utf-8")
EOF
}

case "${1:-}" in
  "")
    sync "$ROOT"
    git -C "$ROOT" status --short -- "${FILES[@]}" 2>/dev/null || true
    ;;
  --check)
    # The sync runs on a copy of the checkout (tracked and new files); this one is only compared with it.
    tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
    git -C "$ROOT" ls-files -co --exclude-standard -z | (cd "$ROOT" && tar --null -T - -cf -) | tar -C "$tmp" -xf - \
      || die "cannot copy the kit"
    sync "$tmp"
    drift=0
    for p in "${FILES[@]}"; do cmp -s "$ROOT/$p" "$tmp/$p" || { echo "✖ $p is out of step with its manifest"; drift=1; }; done
    (( drift == 0 )) || die "bash .github/scripts/dependabot-sync.sh brings them in step"
    echo "✔ every companion file agrees with its manifest"
    ;;
  --only-manifests)
    base="${2:-}"; [[ "$base" =~ ^[0-9a-f]{40}$ ]] || die "--only-manifests <base commit sha>"
    files="$(git -C "$ROOT" diff --name-only "$base"...HEAD)" || die "cannot diff against $base"
    [[ -n "$files" ]] || die "nothing changed since $base"
    other="$(grep -vE "$MANIFESTS" <<<"$files")"
    [[ -z "$other" ]] || die "the branch changes more than Dependabot's manifests: $(tr '\n' ' ' <<<"$other")"
    echo "✔ only Dependabot's manifests changed: $(tr '\n' ' ' <<<"$files")"
    ;;
  --commit)
    branch="${2:-}" head="${3:-}"
    [[ "$branch" =~ ^dependabot/[A-Za-z0-9._/@+-]+$ ]] || die "not a Dependabot branch: $branch"
    [[ "$head" =~ ^[0-9a-f]{40}$ ]] || die "not a commit sha: $head"
    [[ -n "${GH_TOKEN:-}" && "${GITHUB_REPOSITORY:-}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] \
      || die "GH_TOKEN and GITHUB_REPOSITORY are required"
    [[ "$(git -C "$ROOT" rev-parse HEAD)" == "$head" ]] || die "the checkout is not at $head"
    mapfile -t changed < <(git -C "$ROOT" diff --name-only)
    (( ${#changed[@]} )) || { echo "✔ nothing to commit: the companion files already agree"; exit 0; }
    # Only companion files go back: never a manifest, a script or a workflow.
    for p in "${changed[@]}"; do [[ "$p" =~ $COMPANIONS ]] || die "refusing to commit $p (not a companion file)"; done
    [[ -z "$(git -C "$ROOT" ls-files --others --exclude-standard)" ]] || die "untracked files appeared; refusing"
    payload="$(mktemp)"; trap 'rm -f "$payload"' EXIT
    for p in "${changed[@]}"; do jq -n --arg p "$p" --rawfile c "$ROOT/$p" '{path: $p, contents: ($c | @base64)}'; done |
      jq -s --arg repo "$GITHUB_REPOSITORY" --arg branch "$branch" --arg head "$head" '{
        query: "mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid url } } }",
        variables: { input: {
          branch: { repositoryNameWithOwner: $repo, branchName: $branch },
          expectedHeadOid: $head,
          message: { headline: "build(deps): bring the pinned-version companion files in step",
                     body: "Generated by .github/scripts/dependabot-sync.sh (ADR 0041); review it with the bump." },
          fileChanges: { additions: . } } } }' > "$payload" || die "cannot build the commit"
    gh api graphql --input "$payload" --jq '.data.createCommitOnBranch.commit | "✔ committed \(.oid) \(.url)"'
    ;;
  *) sed -n '14,23p' "$0"; exit 2 ;;
esac
