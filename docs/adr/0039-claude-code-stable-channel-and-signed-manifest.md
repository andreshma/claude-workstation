# 0039. Claude Code updates from the stable channel and is checked against its signed manifest

- Status: Accepted
- Date: 2026-11-30

## Context and problem statement

Referred to in code and changelog as ADR-039. It extends the supply-chain pinning of
[0018](0018-supply-chain-pinning-and-signed-releases.md) to Claude Code itself.

Every tool the kit installs is pinned and verified (WS-SEC-016), except the one that runs everything else: Claude Code
auto-updates in the background from the `latest` channel, the default, as soon as a release ships, and nothing checks
what landed (review 360, D-04). A bad release, whether a regression or a compromised build, reaches the workstation on
the next start.

Anthropic publishes the controls for this (code.claude.com/docs/en/setup, checked 2026-11-30):

- `autoUpdatesChannel`: `"latest"` (default) or `"stable"`, "a version that is typically about one week old, skipping
  releases with major regressions"; managed settings can enforce it.
- `minimumVersion`: background updates and `claude update` refuse anything below it; without it, switching to stable
  can downgrade. In managed settings, user and project settings cannot override it.
- Each release publishes `https://downloads.claude.ai/claude-code-releases/<version>/manifest.json` with the sha256 of
  every platform binary (`platforms.<platform>.checksum`) and `manifest.json.sig`, a detached GPG signature by
  "Anthropic Claude Code Release Signing <security@anthropic.com>", fingerprint
  `31DD DE24 DDFA B679 F42D 7BD2 BAA9 29FF 1A7E CACE`, key at `downloads.claude.ai/keys/claude-code.asc`. Linux
  binaries carry no code signature of their own; the manifest is the check. Signatures exist from 2.1.89 onward.

## Decision drivers

- A week of soak catches most bad releases (the same reasoning as Dependabot's 7-day cooldown in the kit).
- Verification against a key pinned in the kit, not one fetched next to what it verifies.
- No downgrade, no blocked start: the owner keeps working on the version they have.

## Considered options

- **A. Stable channel and a minimum version in the managed drop-in, and a ws-audit check of the signed manifest.**
  Enforced above user and project settings; the check is read-only and reports. Costs: features arrive a week later;
  the kit's minimum has to be moved forward now and then.
- **B. `DISABLE_UPDATES` and kit-driven installs of a pinned version.** Full control, but the kit would own every
  Claude Code update and fall behind on security fixes.
- **C. Keep `latest` and only verify the manifest.** Detects a tampered binary but still takes every release on day one.

## Decision

Option A.

- `files/etc/claude-code/managed-settings.json` (installed as the drop-in `50-ws-kit.json` by
  `sudo bash install.sh --managed`) sets `"autoUpdatesChannel": "stable"` and `"minimumVersion": "2.1.332"`, the
  version installed when this was decided, so that switching does not downgrade it.
- The kit ships Anthropic's release key at `~/.local/lib/ws-keys/claude-code.asc`, and `ws-audit` pins its fingerprint.
  On every run `ws-audit` downloads the manifest and signature of the installed version, verifies the signature in a
  throwaway GNUPGHOME (exactly one primary key in the file, a good signature whose primary key is the pinned one, no
  revoked key) and compares the sha256 of the binary (`~/.local/share/claude/versions/<version>`) with the manifest. A
  bad signature, another key or a different checksum fails; a download error only warns.
- `ws-audit` also reports whether the managed drop-in has the stable channel and a minimum.

## Consequences

- Positive: Claude Code updates a week after release, with the worst regressions skipped; a binary that is not the
  release Anthropic signed shows as a failure in the audit; the trust anchor is reviewed in the kit.
- Negative: new features and models that need a newer version arrive later (the docs: "A newly launched model can
  require a Claude Code version newer than the stable channel serves"). Setting `latest` in your own settings does not
  change that, because the managed drop-in wins: change the kit's drop-in and run `sudo bash install.sh --managed`
  again. The minimum version is a kit pin to maintain. If Anthropic rotates its key, `ws-audit` fails until the kit's key
  and fingerprint are updated from the setup page.
