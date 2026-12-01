# 0041. Dependabot pull requests bring their companion files in step through a sync workflow

- Status: Accepted
- Date: 2026-11-30

## Context and problem statement

Referred to in code and changelog as ADR-041. It completes the pinning of
[0018](0018-supply-chain-pinning-and-signed-releases.md) for the pins Dependabot keeps current.

The kit repeats some pinned versions on purpose. An npm package pinned in `files/home/.local/lib/ws-npm/<name>/`
(`package.json`, `package-lock.json`) also has its version, sha512 and prerelease flag in
`files/mcp-servers.lock.json`, the lock a person reviews (WS-AI-009), and its version in the generated tables of
`docs/governance/AI-BOM.md` (WS-GOV-002). A hash-pinned Python tool (`files/home/.local/lib/ws-py/<tool>/requirements.in`
and `requirements.txt`) also has its version in its row of `files/home/.local/lib/ws-tools.lock` (WS-SEC-016). CI's
bandit (`.github/requirements/bandit`) also had its version in `BANDIT_VERSION` in `ci.yml`, for the SBOM.

Dependabot edits only the manifest. The three PRs open on 2026-11-30 (#30 `@azure/mcp`, #31 bandit, #32 checkov) all
failed the "Security suites" job: `tests/supply-chain.sh`, `tests/ai-bom.sh` and `tests/compliance.sh` for the npm one,
`tests/supply-tools.sh` and `tests/pin-staleness.sh` for the two pip ones. Each needed a person to check out the branch,
run `bump-pinned.sh` or edit the lock and the workflow, and push: the weekly bumps piled up instead.

## Decision drivers

- One edit by Dependabot must be enough for a green run; the review moves to the pull request, not to a checkout.
- The reviewed copies stay: the MCP lock is what `ws-pinned` and `ws-audit` verify against, and the AI-BOM is a
  document people read. Neither may be written by anything that runs code from the bumped package.
- Least privilege for any automation that writes to the repository: no `pull_request_target`, no checkout of untrusted
  code with a write token, no credentials left in the checkout, zizmor clean.
- `GITHUB_TOKEN` cannot change files under `.github/workflows/` (that needs the `workflows` permission, which it never
  has), and a commit made with it starts no workflow.

## Considered options

- **A. A sync workflow on Dependabot's PRs.** `.github/workflows/dependabot-sync.yml` regenerates the companion files
  with `.github/scripts/dependabot-sync.sh` and commits them back to the Dependabot branch. The copies stay where
  people and tools read them. Costs: a workflow with a write token to maintain; the commit is by `github-actions[bot]`,
  and Dependabot treats a PR with someone else's commit as edited and may stop rebasing it on its own (`@dependabot
  recreate` starts over, and the workflow runs again); CI has to be started on the new commit explicitly.
- **B. Derive every version from its manifest.** No copies, nothing to sync. Costs: `mcp-servers.lock.json` would stop
  being the reviewed pin that `ws-pinned` and `ws-audit` compare against (0018), and the AI-BOM would have to stop
  showing versions or stop being a committed document; both are larger changes to verified paths than the problem.
- **C. Keep finishing each PR by hand** with `bump-pinned.sh`. Nothing new to maintain, but every weekly PR fails
  until someone checks it out.

## Decision

Option A, with one piece of B where A cannot reach: a version that lives in a workflow file.

- `.github/scripts/dependabot-sync.sh` rewrites, from the manifests, `files/mcp-servers.lock.json` and
  `docs/governance/AI-BOM.md` (through `bump-pinned.sh <name>` without a version, for every `ws-npm` folder the lock
  installs from) and the version column of every `pypi:` row of `ws-tools.lock` (alignment kept). It only reads and
  writes files: nothing is downloaded, installed or run. `--check` reports drift without writing;
  `--only-manifests <base>` fails when the branch changed anything but Dependabot's manifests; `--commit <branch>
  <sha>` sends the changed companion files (and nothing else) as one commit through the GraphQL
  `createCommitOnBranch` mutation, which GitHub signs and refuses if the branch moved past `<sha>`.
- `.github/workflows/dependabot-sync.yml` runs on `pull_request` (never `pull_request_target`) for changes under
  `ws-npm/`, `ws-py/` and `.github/requirements/`, only when the PR's author is `dependabot[bot]` and its head branch
  is in this repository. Top-level `permissions: {}`; the job has `contents: write` (the commit) and `actions: write`
  (to start `ci.yml`, which gains a `workflow_dispatch` trigger, on the new commit). The checkout keeps no credentials.
  Order: `--only-manifests` against the PR's base, sync, `--commit`, then `gh workflow run ci.yml` on the branch.
- `BANDIT_VERSION` leaves `ci.yml` (the workflow token could not write it): `sbom.py` reads the version of each CI
  Python tool from `.github/requirements/<tool>/requirements.in`, as `pin_staleness.py` already did.
- A prerelease without `prereleaseReason` still fails (`bump-pinned.sh`): the reason is a person's to write.
  Narrative text that mentions a version (the gap of WS-AI-009, the threat model, ADRs, `CHANGELOG.md`) is not
  rewritten; the reviewer updates it when it matters.
- `bump-pinned.sh` and the manual steps in the runbook stay for a pin moved by hand and for a PR the workflow could not
  finish.
- `tests/dependabot-sync.sh` covers the script (npm and pip drift, alignment, the prerelease refusal, the manifest-only
  rule, the commit payload with a fake `gh`) and lints the workflow (trigger, condition, permissions, credentials, no
  expression inside `run:`).

## Consequences

- Positive: a Dependabot PR arrives green with the lock, the AI-BOM and `ws-tools.lock` already in it, as one signed
  commit the reviewer reads with the bump; the drift check is also available locally (`--check`).
- Negative: a workflow with write access to Dependabot branches to maintain; its first real run has to be watched (the
  `ci.yml` dispatch on the synced commit). Once the sync has committed, Dependabot may no longer rebase that PR by
  itself; `@dependabot recreate` gives a fresh branch that the workflow syncs again. A version mentioned in prose can
  still be stale after the merge. If a Dependabot PR ever needs a change outside its manifests, the sync refuses and
  the PR is finished by hand as before.
