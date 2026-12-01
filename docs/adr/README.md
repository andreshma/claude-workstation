# Architecture Decision Records

This folder holds the architecture decisions of claude-workstation in [MADR](https://adr.github.io/madr/) format: one
file per decision, with its context, the options considered, the decision and its consequences. A record is immutable
once accepted: a later decision does not edit it, it adds a new record that supersedes or amends the earlier one. Code
comments and the changelog refer to a record as `ADR-0NN` (for example `ADR-013` for record 0013).

| # | Title | Status |
|---|---|---|
| 0001 | Not recorded in this repository | Not applicable |
| 0002 | Not recorded in this repository | Not applicable |
| 0003 | Not recorded in this repository | Not applicable |
| 0004 | Not recorded in this repository | Not applicable |
| 0005 | Not recorded in this repository | Not applicable |
| 0006 | Not recorded in this repository | Not applicable |
| 0007 | Not recorded in this repository | Not applicable |
| [0008](0008-local-first-telemetry.md) | Local-first telemetry | Accepted, amended by [0014](0014-local-opentelemetry-collector.md) |
| [0009](0009-model-routing-with-confirmation.md) | Model routing per task, with confirmation | Accepted |
| [0010](0010-telegram-remote-control.md) | Notifications and replies over Telegram | Accepted, amended by [0013](0013-minimum-protection-floor.md) and [0035](0040-telegram-pin-lockout-reply-window-and-client-tabs.md) |
| [0011](0011-personal-configuration.md) | Personal configuration versioned outside the kit | Accepted |
| [0012](0012-per-tab-protection.md) | Three per-tab protection levels for Claude | Accepted, partly superseded by [0013](0013-minimum-protection-floor.md) and, for solo mode, by [0016](0016-solo-mode-inside-the-sandbox.md) |
| [0013](0013-minimum-protection-floor.md) | A minimum protection floor that no mode turns off | Accepted, implemented in phases; strict base and managed policy in [0019](0019-strict-base-and-level-profiles.md) |
| [0014](0014-local-opentelemetry-collector.md) | Local OpenTelemetry collector and full on-machine logging | Accepted, amended by [0042](0042-opentelemetry-attributes-per-repository.md) |
| [0015](0015-english-names-and-language-selector.md) | English names and a language selector | Accepted |
| [0016](0016-solo-mode-inside-the-sandbox.md) | Solo mode inside the sandbox, with an expiry | Accepted, amended by [0022](0022-solo-mode-without-excluded-commands.md) |
| [0017](0017-defence-in-depth-for-agent-configuration.md) | Defence in depth for agent configuration and untrusted content | Accepted |
| [0018](0018-supply-chain-pinning-and-signed-releases.md) | Supply-chain pinning and signed kit releases | Accepted |
| [0019](0019-strict-base-and-level-profiles.md) | Strict base settings with level profiles and an optional managed drop-in | Accepted, amended by [0028](0028-network-per-level-mcp-egress-and-settings-menu.md) and [0032](0032-full-level-without-project-settings-or-mcp.md) |
| [0020](0020-agent-scoped-identities.md) | Agent-scoped identities per tab | Accepted, amended by [0021](0021-per-tab-profiles.md) and [0023](0023-git-gate-agent-trailer-and-throwaway-repositories.md) |
| [0021](0021-per-tab-profiles.md) | Per-tab profiles: Claude organisation, Azure tenant, credentials and memory per tab | Accepted, amended by [0030](0030-aws-credentials-per-profile.md) |
| [0022](0022-solo-mode-without-excluded-commands.md) | Solo mode keeps every command in the sandbox; network tools are an audited, time-boxed opt-in that asks | Accepted, amended by [0028](0028-network-per-level-mcp-egress-and-settings-menu.md) |
| [0023](0023-git-gate-agent-trailer-and-throwaway-repositories.md) | Git gate: an Agent-Session trailer on agent commits, and throwaway repositories | Accepted |
| [0024](0024-mcp-server-confinement-and-allow-list.md) | Local MCP servers in bubblewrap (ws-mcp-jail) and a managed MCP allow list | Accepted |
| [0025](0025-mcp-server-keepalive.md) | Local MCP servers restarted by a stdio keepalive proxy (ws-mcp-keepalive) | Accepted |
| [0026](0026-telegram-notification-policy-and-pin-input.md) | Telegram notification policy (approvals, digest, quiet hours) and PIN input that just works | Accepted, amended by [0040](0040-telegram-pin-lockout-reply-window-and-client-tabs.md) |
| [0027](0027-mcp-stdio-policy-filter-and-tool-pinning.md) | A policy filter in the stdio path of every local MCP server, with tool-definition pinning | Accepted |
| [0028](0028-network-per-level-mcp-egress-and-settings-menu.md) | Network egress per protection level, an egress proxy for jailed MCP servers, and a Settings menu | Accepted |
| [0029](0029-per-tab-resources-and-fixed-width-status-bar.md) | Per-tab resources from one /proc sampler, and a status bar of fixed-width segments | Accepted |
| [0030](0030-aws-credentials-per-profile.md) | AWS CLI credentials per profile, and the SSO caches that stay shared | Accepted |
| [0031](0031-finder-work-view-per-project.md) | A «work» view in the finder: one row per project, built from cached data only | Accepted |
| [0032](0032-full-level-without-project-settings-or-mcp.md) | The full level loads no project settings and no MCP server | Accepted |
| [0033](0033-cross-session-messages-held-or-refused.md) | Messages from other Claude sessions: held by default, refused at full and in custom profiles | Accepted |
| [0034](0034-azure-mcp-read-only-by-default.md) | The Azure MCP server starts read-only | Accepted |
| [0035](0035-mempalace-logs-readable.md) | MemPalace's operational logs are readable inside the denied palace | Accepted |
| [0036](0036-keyed-audit-anchors-and-jailed-pre-push-scanners.md) | Keyed audit anchors (HMAC key in Windows Credential Manager), and pre-push scanners in a jail | Accepted |
| [0037](0037-per-tab-isolation-at-use-time.md) | Per-tab isolation at use time: credentials, pins, fence and Anthropic traffic per profile | Accepted |
| [0038](0038-auto-allow-inside-the-sandbox-with-explicit-asks.md) | Auto-allow inside the sandbox at normal and full, with explicit asks | Accepted |
| [0039](0039-claude-code-stable-channel-and-signed-manifest.md) | Claude Code updates from the stable channel and is checked against its signed manifest | Accepted |
| [0040](0040-telegram-pin-lockout-reply-window-and-client-tabs.md) | Telegram: a PIN lockout that turns the channel off, and minimal messages for client tabs | Accepted |
| [0041](0041-dependabot-sync-workflow.md) | Dependabot pull requests bring their companion files in step through a sync workflow | Accepted |
| [0042](0042-opentelemetry-attributes-per-repository.md) | OpenTelemetry attributes per repository, set where each tab's Claude starts | Accepted |

Records 0001 to 0007 are not in this repository. Its history mentions 0001 to 0006 only as part of a design
document that was never part of it, and nothing mentions 0007; the code, the changelog and the other documents do not
refer to any of them, so they are not reconstructed here. Records 0008 to 0010 were recorded retroactively from the
changelog and the code that implements them; each says so in its context.

To add a record, copy [template.md](template.md) to `NNNN-kebab-title.md` with the next number, fill in every section,
add a row to this table and link the record from the pull request that implements the decision.
