# 0036. Keyed audit anchors, and pre-push scanners in a jail

- Status: Accepted
- Date: 2026-11-30

## Context and problem statement

The 360 review (A-sandbox, T7 high, T8 medium, A4 high) found two places where a process running as the owner,
outside Claude's sandbox, could defeat a control without leaving a trace.

**The audit chain (WS-SEC-011).** Every line of `~/.claude/audit` carries the sha256 of the line before it, and on
session end the day's head was appended to `%UserProfile%\ws-telemetry\audit-anchors.txt`. The hash had no key and
the anchor was written only on `end`, so a process outside the sandbox could: delete the unanchored tail; edit a line,
recompute every `prev` and rewrite the anchor; strip `prev` from every line (the verifier read them as lines from
before the chain); or delete every day file (with no file, no anchor was checked). The anchor path came from
`.winhome`, a file inside the audit folder itself, so it could be redirected (T8).

**The pre-push gate (A4).** At the normal level `git push` is excluded from the sandbox, and so is its pre-push hook.
That hook ran checkov, which loaded Python from the repository through its `.checkov.yaml` (`external-checks-dir`;
reproduced), and clippy (which builds the crate: `build.rs`, procedural macros) and tflint (which loads the plugins a
`.tflint.hcl` names). A cloned repository could therefore run code outside the sandbox on the owner's next push.

## Decision drivers

- Owner rule R40: secrets only in `ws-secret` (Windows Credential Manager); nothing leaves the machine without asking.
- The audit hook runs on every tool call: it must not wait for Windows.
- A push must keep working where bubblewrap cannot run (inside another sandbox, no user namespaces).

## Considered options

- **A. Keyed anchors, key in Windows Credential Manager (chosen).** An HMAC per anchor, computed by `ws-secret hmac`
  in PowerShell, so the key never reaches Linux, argv or a file; anchors chained to the line before; written often.
- **B. A key file in Linux (0600).** Simple and fast, but any process running as the owner reads it: no gain.
- **C. Only an off-machine anchor (Telegram, Rekor).** The strongest evidence, but data leaves the machine on every
  anchor and needs a network; the owner's rule makes it opt-in.
- For A4: **D. Jail the scanners (chosen)** through `ws-mcp-jail`; **E. drop checkov and tflint from pre-push**,
  which loses a check the owner relies on; **F. keep them and only pass `--config-file`**, which still runs them with
  the owner's HOME and network.

## Decision

**Audit (T7, T8).** `audit.sh` anchors the day's head on `start`, on `end`, on the first line of a day and every 50
lines or 15 minutes, in the background (`setsid`), each anchor as `<day> <head> <lines> <time> mac=<hmac>`. The HMAC
is HMAC-SHA256 keyed by `ws/audit-anchor` (256 random bits, made on first use) over `ws-audit-anchor/v1 <day> <head>
<lines> <time> <sha256 of the anchor line before>`; `ws-secret hmac` computes it in Windows from stdin. When Windows
cannot be reached the anchor says `mac=unavailable`. The anchor path comes from `~/.config/ws-audit/audit.conf`
(`anchors=`, written from `%UserProfile%` on first use; protected by the guard and the deny rules), never from the audit
folder. `ws-audit --verify-log` fails when: a MAC does not match (an anchor rewritten, forged with another key, or one
dropped from the middle); an anchor without a MAC follows keyed ones; the MACs cannot be computed; the anchor file is
missing, a link or inside the audit folder; anchors exist and every day file is gone; an anchored day within the
retention lost its file; a line without `prev` appears after the chain started or on a day after the first anchor.
`offsite=telegram` in the same config sends the previous day's last anchor to the owner's Telegram chat once a day;
it is off by default.

**Pre-push (A4).** checkov and tflint run through `ws-mcp-jail` (`--no-net`, the repository and the kit's config
read-only, an empty HOME, a working folder outside the repository) with the kit's config: `--config-file
~/.config/ws-gate/checkov.yaml` and `--config ~/.config/ws-gate/tflint.hcl` (the bundled ruleset, no plugins). Where
the jail cannot run, or refuses a path (a repository on `/mnt/c`), they still get the kit's config, an empty HOME and
a folder outside the repository, and the gate says so. clippy is no longer run on push. osv-scanner (network, no
repository code) and gitleaks are unchanged.

## Consequences

- Positive: rewriting the log, its anchors or both is detected unless the attacker can also call the Windows key; the
  window for an undetected tail deletion drops from a session to at most 50 lines or 15 minutes. A repository can no
  longer run code through the pre-push scanners.
- Negative: a process running as the owner outside the sandbox can still ask `ws-secret hmac` for MACs (it reaches
  Windows as the owner) and can delete the newest unanchored lines together with the newest anchors; only the opt-in
  off-machine head closes that. Verification needs Windows interop (it fails, rather than passes, without it). Each
  anchor starts PowerShell in the background (about a second, never on the hook's path). Anchors written before this
  version have no MAC and are accepted only before the first keyed one.
- Negative: clippy findings are no longer seen at push time; run `cargo clippy` in CI. A push in a repository the jail
  refuses runs the scanners unjailed (with a note).
