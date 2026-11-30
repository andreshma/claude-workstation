# 0033. Messages from other Claude sessions: held by default, refused at full and in custom profiles

- Status: Accepted
- Date: 2026-11-30

## Context and problem statement

Referred to in code and changelog as ADR-033. Claude Code 2.1.224 and later lets one session list the others
(`ListAgents`) and send them text (`SendMessage`). It is on with nothing to enable, on WSL 2 too, and the kit never set
it. With no setting, a session that prompts for permissions delivers every message from another session to Claude
(code.claude.com/docs/en/cross-session-messaging, «Control inbound messages», read 2026-11-30).

The 360 review found two problems with that default (B-01, A11):

- **Across organisations.** A tab of a custom profile (another client's account and tenant, ADR 0021) can list and
  message the owner's work sessions and the other clients' tabs, and be messaged by them. The fence keeps the files
  apart; messaging went around it.
- **Across levels.** A tab working on an untrusted repository at `full`, or one an injection has taken over, can send
  instructions to a solo tab, which runs in auto mode.

The owner does use messaging between his own sessions (another of his sessions messaged this one on the day of the
fix), so turning it off everywhere is not an option.

## Decision drivers

- A message from another session is untrusted text: Claude Code tells the receiver it did not come from the user,
  but it still reaches the model unless the setting stops it.
- Organisations must not reach each other through the owner's machine (ADR 0021).
- The owner keeps messaging between his own sessions, with a say in what reaches Claude.
- The setting must not be one a repository can loosen. Per the settings reference (`crossSessionInbound`), Claude Code
  reads managed settings, then `--settings`, then user settings and applies the first value; a project or local value
  applies only when it is stricter (`refuse` > `hold` > `accept`).

## Considered options

- **A. Leave it unset.** Today's behaviour: every message is delivered to a prompting session.
- **B. `refuse` everywhere, plus a deny on `SendMessage` and `ListAgents` (the review's proposal).** Closes both
  problems and ends the owner's own use of the feature, subagent and teammate messaging included.
- **C. `hold` at normal, solo and bare; `refuse` at full; `refuse` plus the deny in custom-profile tabs.**
- **C′. As C, but `accept` at normal and bare (chosen, see the amendment below).**
- **D. The same as C through the managed policy.** Would also cover a `claude` typed by hand, but needs `sudo` and the
  kit keeps the managed drop-in optional (ADR 0019).

## Decision

Option **C**, in the profiles `tmux-level` generates (passed with `--settings`, so neither user nor repository
settings can loosen them).

- `full`: `"crossSessionInbound": "refuse"`, always: a repository you do not trust gets nothing from your sessions.
- **Amendment (2026-11-30, owner).** `hold` has no approve dialog: a held message never reaches Claude unless the owner
  copies it, which ends the coordination between the owner's own work sessions (a MemPalace-ops session reporting a
  bug to this one, for example). The cross-organisation risk this record closes lives in custom-profile tabs and at
  `full`, which still refuse. So `normal` and `bare` default to `"accept"`; the solo variants keep `"hold"`, because
  solo runs unattended and a message from a tab that read hostile content would otherwise steer it with no one
  watching.
- The solo variants (and, before the amendment, `normal` and `bare`): `"hold"`. Each message shows as a notice and is not delivered to Claude. The
  full text is in the transcript viewer (Ctrl+O); the owner acts on it, or pastes what he wants Claude to see. The
  docs say an explicitly held message is delivered only when an `accept` later applies, and the `/config` row is
  hidden while `--settings` sets the key, so the owner changes it in a plain shell:
  `~/.config/claude-levels/inbound` with `hold`, `accept`, `refuse` or `default` (no key: Claude Code's per-message
  rule, the behaviour before this record). `full` ignores the file. The guard keeps `~/.config/claude-levels` the
  owner's.
- A custom profile's tab (`tmux-level --fenced`, used by `claude-resume` for every kit start): `"refuse"`, and
  `SendMessage` and `ListAgents` in `permissions.deny`, so the tab can neither be messaged nor list or message any other
  session. If that copy cannot be written, `claude-resume` does not start Claude.
- `ws-audit` checks the generated profiles (full refuses; solo holds and normal accepts unless the owner's file says
  otherwise; `accept` in solo warns), the user settings (`accept` warns) and every custom profile's fenced copy (no refusal fails).

## Consequences

- Positive: no other session, of another organisation or of an untrusted repository, can put text in front of Claude
  in a kit tab without the owner seeing it first; custom-profile tabs are cut off both ways.
- Negative: messages between the owner's own sessions no longer reach Claude on their own at normal and solo. They
  show as notices; `accept` in the inbound file restores automatic delivery, `default` restores the per-message rule.
- Negative (custom profiles): denying `SendMessage` also removes messaging to subagents and agent-team teammates,
  because the same tool serves them (cross-session-messaging, «Turn off cross-session messaging»). Subagents still
  run: the `Agent` tool stays (checked with the real Claude Code 2.1.332: the tool list loses `ListAgents`, keeps
  `Agent`), but a running subagent cannot be resumed or messaged, and agent teams cannot coordinate there.
- Negative: a `claude` typed by hand, outside the kit's launchers, keeps Claude Code's default; only the managed policy
  could change that (option D).
- Unverified: the delivery of a real message between two live sessions under `hold` and `refuse`. The values were
  checked as accepted by Claude Code (no invalid-value warning) and against the documentation, not with two sessions.
