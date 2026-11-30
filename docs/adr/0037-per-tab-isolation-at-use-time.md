# 0037. Per-tab isolation at use time: credentials, pins, fence and Anthropic traffic per profile

- Status: Accepted; amends [0021](0021-per-tab-profiles.md)
- Date: 2026-11-30

## Context and problem statement

Referred to in code and changelog as ADR-037.

The adversarial review of per-tab isolation (360 review, reviewer B, findings B-01…B-21) found that the design of
[ADR 0021](0021-per-tab-profiles.md) holds (one library, credential folders denied as a whole, a memory gate that
fails closed) but its edges leak, many at the normal level and without a sandbox escape:

- A profile chose the environment only when a shell started: after a `cd` into a project pinned to another
  profile, `claude`, `az` and `gh` ran with the old organisation's credentials (B-07).
- git fell back to Git Credential Manager, one store for every profile, and saved each working token in every helper
  (B-05); a profile's `GIT_SSH_COMMAND` survived a switch (B-06).
- The guard missed `env --unset=VAR`, `env -u"VAR"`, `bash -c "unset …"` and `eval "$(ws-profile --export OTHER)"`
  (B-12), `aws configure set|import`, which can point a profile at another profile's token in the shared SSO cache
  (B-04), and Windows programs, which run as the owner's Windows identity whatever the tab (B-11).
- The fence missed `~/.claude.json`, the other profiles' state and logs, and work tabs could read what every tab
  writes to one place (B-09).
- A client's tab sent Anthropic the same telemetry, error reports and `/feedback` as the owner's own tabs.

The question: what has to hold at the moment a command runs, not only when a tab starts, so that one client's tab
cannot act with, read, or send out another organisation's material?

## Decision drivers

- Checks at use time: the shell's environment, the folder a command runs in and the command itself.
- Owner decisions of 2026-11-30: D5 (`personal` stays shared with work), D18 (no Anthropic telemetry, error
  reports or `/feedback` from client tabs, the owner's local OTel kept).
- No new account system and no change to the built-in profiles beyond what a custom profile needs.
- Defense in depth: the guard catches what a wrapper misses, and the other way round; neither is the boundary alone.

## Considered options

- **A. Checks at use time in the existing layers** (shell functions, `claude-resume`, the guard, the fence, the
  profile's exports). Small, testable, keeps the one-library design; each layer can be bypassed on its own by a
  command it cannot parse, so they are layered.
- **B. A Linux user per client.** The strongest boundary (file permissions, its own keyring and caches), but every
  tool, tab and the Windows side would need a second login; rejected for now (the review rejected it too).
- **C. A tmux server per profile for every profile.** Separates the sockets, but splits the work view and the
  status bar; kept as an option per profile (owner decision D10), not the default.

## Decision

Option A, in these parts:

1. **git per profile (B-05, B-06, B-18).** A custom profile exports command-scope git config that clears every
   credential helper and leaves only `!gh auth git-credential` (its `GH_CONFIG_DIR`); `git_ado=az` adds Azure DevOps
   through the profile's az login. Its `GIT_SSH_COMMAND` is dropped when the next profile has no key. gh logins use
   `--insecure-storage` in the profile's denied folder, never the shared keyring.
2. **Pins at use time (B-07).** `claude`, `az`, `gh` and `aws` refuse in a folder pinned to another profile,
   `claude-resume` does not start Claude there unless `ws-profile tab` chose the profile (`--pin-override`), the prompt
   warns, and the guard blocks Claude's cloud, Claude and git network commands there.
3. **Guard (B-04, B-10, B-11, B-12, B-19, B-20).** One block that reads what the shell runs, quoted bodies of
   `sh -c` and `eval` included. A Windows program in a custom profile's tab **asks** (blocked in solo): it is the
   owner's identity, so the owner decides, case by case.
4. **Fence (B-09).** Other Claude dirs' state and logs, and, once a custom profile exists, what every tab writes to
   one place (MemPalace copies, audit log, resurrect pane contents, `~/logs`), for every tab.
5. **Anthropic traffic (D18).** A custom profile's tabs set `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`, in the
   shell (`wsp_exports`) and in the fenced settings' `env`. Per the Claude Code documentation (env-vars,
   data-usage#telemetry-services, read 2026-11-30) this turns off usage metrics, error reports, `/feedback` (and
   `/bug`, `/share`, Claude-drafted feedback, whose transcripts Anthropic keeps 5 years), the session survey's
   transcript upload, release notes and auto-update, and feature-flag fetching. The OTel export variables
   (`CLAUDE_CODE_ENABLE_TELEMETRY`, `OTEL_*`) are not touched: the documentation treats exporters you configure as a
   separate path ("[3P telemetry]"). `ws-audit` fails a custom profile's fenced copy without it; the guard keeps
   Claude from unsetting it.
6. **Unix sockets (B-10).** The sandbox blocks them only with the optional seccomp helper ("The seccomp filter is
   optional and adds Unix domain socket blocking. Install it with `npm install -g @anthropic-ai/sandbox-runtime`",
   code.claude.com/docs/en/sandboxing, read 2026-11-30). The kit pins the package (`ws-pinned`, no install scripts)
   and links it to `~/.npm-global/lib/node_modules`, which Claude Code 2.1.x searches after npm's global root (read
   from the binary: a Node upgrade under fnm would otherwise lose a plain `npm install -g`). `ws-sandbox-probe`
   fails closed and runs in `ws-verify` and `ws-audit`; the guard also refuses tmux beyond reading, since the tmux
   server runs what it is told outside the sandbox.
7. **Who a profile is (B-14, B-16, B-04, B-13, B-15, B-21).** Its Claude organisation is recorded at the first login
   and compared at every login, tab switch and audit; its CLAUDE.md can be an overlay or none; its AWS SSO session
   gets a random name; the work view's popups, the bar's subscription and the switcher use the pane's profile; a
   jailed MCP server keeps a state dir per profile.
8. **`personal` stays shared with work (D5): accepted risk B-08.** `personal` is a consumer account: under the
   consumer terms its data may be used for training with 5-year retention when that setting is on. It keeps work's
   conversation store and memory=on, and the fence treats work and personal as one. Mitigations: keep `personal` out
   of client repos (pins enforce it at use time), and check the account's privacy setting
   (claude.ai/settings/data-privacy-controls). Owner: the workstation owner. Review: at the monthly review
   (docs/governance/REVIEW-CADENCE.md) or when a client contract forbids consumer accounts near its code.

## Consequences

- Positive: a `cd` cannot silently change which organisation a command acts for; git, SSH and gh credentials stay per
  profile; the guard's known evasions of the review are closed; a client's tab sends Anthropic only the conversation
  itself.
- Negative: `claude`, `az`, `gh` and `aws` are shell functions now (`command az` bypasses them). A tab switched over a
  pin with `ws-profile tab` and then restarted by a level change (`tmux-level`) is refused by `claude-resume`
  until switched again. Client tabs lose `/feedback`, auto-update in that tab, release notes and features behind
  feature flags (Remote Control among them). Work tabs are fenced from the audit log and `~/logs` once a custom
  profile exists, so `ws-audit` run by Claude there cannot read the audit log. With git's helper reset, a host other
  than GitHub (and Azure DevOps with `git_ado=az`) asks for credentials in a client tab.
- Still open: B-08 (accepted, above); the SSO token cache and kubelogin cache stay shared (no override); B-17 (Telegram
  screen text from client tabs) is outside this ADR; an `aws` shim per profile with its own HOME (which would move
  the SSO cache) is not done, because HOME also moves every other config the CLI and its plugins read.
- Follow-up, owner decision D10 (optional tmux server per profile, `ws-profile isolate NAME`): not in this change. The
  design it needs: a `TMUX_TMPDIR` per profile (0700) and a server started with a generated config that sets its own
  `@resurrect-dir` before `~/.tmux.conf` (otherwise both servers' tmux-resurrect and continuum overwrite the same
  `last`); `WS_PROFILE_SERVER` in that server's global environment for `accounts.sh`; each server's socket folder
  in the fence of every other profile (denied to the sandbox, so even without the seccomp helper a tab cannot reach
  another profile's server); and the work view listing every server read-only, with "attach" as its only action.
  With the seccomp helper (part 6) and the guard's tmux rules, the shared server is no longer reachable from Claude,
  which is why this is the lowest priority.
