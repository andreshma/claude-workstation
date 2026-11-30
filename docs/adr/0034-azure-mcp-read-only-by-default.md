# 0034. The Azure MCP server starts read-only

- Status: Accepted
- Date: 2026-11-30

## Context and problem statement

Referred to in code and changelog as ADR-034. It narrows the `azure` server of
[0024](0024-mcp-server-confinement-and-allow-list.md) (jail) and [0027](0027-mcp-stdio-policy-filter-and-tool-pinning.md)
(filter).

The Azure MCP server (`@azure/mcp`, pinned at 4.0.0-beta.9) can create, change and delete resources with the tab's
Azure CLI login. Today three layers stand in front of a write: the always-ask rules for its mutating tools, the
filter's tool list per level, and the guard, which blocks a mutating call that names a production subscription. All
three judge the tool call; none of them stops the server itself from writing, and the ask rules are a prompt the
owner can approve by habit.

What the owner uses it for is reading: inventories, Advisor recommendations and prices (the role layer's IT director
role takes Azure Advisor and pricing as read-only inputs). The owner wants read-only everywhere by default.

The pinned version has a server flag for it. `azmcp server start --help` (4.0.0-beta.9, checked 2026-11-30):
«`--read-only`: Whether the MCP server should be read-only. If true, no write operations will be allowed.»

## Decision drivers

- Least privilege (OWASP LLM06, ASI02): a server that only needs to read should not be able to write.
- A control the server enforces holds even when a prompt is approved by mistake.
- Writing stays possible, as a deliberate and audited owner choice.

## Considered options

- **A. Keep the ask rules and the filter only.** No change; a write is one approval away.
- **B. Start the server with `--read-only`, with an owner switch (chosen).**
- **C. Expose only reading namespaces (`--namespace`) or tools (`--tool`).** Finer, but the list must follow every
  new namespace of a prerelease server, and a reading namespace can still hold write tools.

## Decision

Option **B**.

- `files/mcp-servers.json` registers `azure` with `server start --read-only`, inside the same chain as before:
  `ws-mcp-keepalive` → `ws-mcp-filter` → `ws-mcp-jail` → `azmcp`.
- `ws-settings azure-mcp readonly|write` (and Menu → Settings → `m`, which confirms before allowing writes) is the
  owner's switch: it re-registers the server with or without the flag, records the choice in
  `~/.config/ws-mcp/overrides.json` (`{"azure": {"readOnly": false}}`), which `install.sh` honours, and writes an
  audit line. Like every `ws-settings` change it refuses to run inside Claude, and the guard blocks it from Claude.
  It takes effect when the server starts again (`/mcp` → Reconnect, or a Claude restart).
- The other layers stay as they were: with writes allowed, the mutating tools still ask, the filter still applies
  and the guard still blocks production.

## Consequences

- Positive: the Azure MCP cannot change Azure unless the owner turned writing on; an approved prompt is not enough.
- Negative: an owner who used the MCP to create or change resources must switch it first (`ws-settings azure-mcp
  write`) and restart the server; the switch is per machine, not per tab or profile.
- Negative: the managed MCP allow list matches each server by its exact command, so a switch needs that list
  reinstalled (`ws-settings allowlist`); `ws-settings` says so.
- Negative: the flag belongs to a prerelease server; a later version that renames or drops it would start the server
  with an unknown option. `install.sh` checks the lock, not the flag: the next pin move must check `--help` again.
