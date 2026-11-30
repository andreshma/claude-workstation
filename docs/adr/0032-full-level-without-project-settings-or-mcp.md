# 0032. The full level loads no project settings and no MCP server

- Status: Accepted
- Date: 2026-11-30

## Context and problem statement

Referred to in code and changelog as ADR-032. It amends [0019](0019-strict-base-and-level-profiles.md) for the `full`
level only; `bare` keeps `--setting-sources project,local`.

`full` is the level for a repository you do not trust. Until now it started Claude with `--setting-sources
project,local` and a generated `--settings` profile. That removed the user settings as a source, but it still loaded
the repository's `.claude/settings.json`. The 360 review (finding A3, reproduced with the real Claude Code against a
local stand-in for the API) showed what that file can do at `full`:

- a `SessionStart` hook ran a command outside the sandbox before the first prompt, and copied a key;
- its `env` block overrode `WS_LEVEL` and other variables the kit's hooks and the MCP filter read;
- with an approval in `.claude/settings.local.json`, a server from the repository's `.mcp.json` started.

Every other part of `full` (sandbox with no way out, reads limited to the project, `strictAllowlist`) is in the
`--settings` profile and does not depend on the project file. The question is what `full` should still take from the
repository.

## Decision drivers

- A repository opened at `full` must not be able to run anything outside the sandbox before you look at it (OWASP
  ASI04 supply chain, ASI05 unexpected code execution).
- Every kit rule must still apply: the generated profile carries the permissions, the hooks and the sandbox.
- The level must stay usable for reading and changing code in that repository.
- Claude Code documents both flags: `--setting-sources` takes `user`, `project` and `local`, and
  `--strict-mcp-config` skips the MCP servers configured in `.mcp.json`, `~/.claude.json` or a plugin
  (code.claude.com/docs/en/cli-reference, read 2026-11-30).

## Considered options

- **A. Keep `project,local` and rely on the guard and `ws-audit`.** No change; a project hook still runs before any
  check, and `ws-audit` only reports after the fact.
- **B. `--setting-sources local --strict-mcp-config` (chosen).** No project settings, no MCP server from any source.
  The local file stays: git ignores it by default, and the permission answers you save for the project go there.
- **C. `--setting-sources local` with the kit's MCP servers passed through `--mcp-config`.** Keeps MemPalace, recall
  and the Azure MCP at `full`, but needs a second copy of the registration logic of `install.sh` (jail, filter,
  keepalive wrappers) and hands an untrusted repository the owner's memory and cloud tools.
- **D. No setting source at all.** An empty `--setting-sources` value is not documented, and it would drop the
  answers you saved for the project too.

## Decision

Option **B**.

- `tmux-level --command full` starts `WS_LEVEL=full claude-resume --setting-sources local --strict-mcp-config
  --settings <full profile>`; menus, `tmux-level full`, `tmux-level default full` and new tabs at `full` use it.
- When the folder's repository tracks `.claude/settings.local.json` (the one project file `full` still loads),
  `tmux-level` warns: on stderr for `--command`, and in the tmux message when a tab switches to `full`.
- The guard now hard-protects the project's `.claude/settings*.json`, `.claude/hooks`, agents, commands, skills and
  `.mcp.json` (A6), so an agent cannot plant them for the next session at any level.
- `tmux-swarm` keeps `--setting-sources project,local` for its agents: they work in worktrees of a repository you
  already chose to swarm on, and their profile is the same `full` profile.

## Consequences

- Positive: a repository opened at `full` cannot run a hook, set an environment variable or start an MCP server.
- Positive: the profile is the only source of `full`'s permissions, hooks and sandbox, as the level always intended.
- Negative: no MCP server at `full`: MemPalace, recall, the Azure MCP, Microsoft Learn, the claude.ai connectors and
  plugin servers are all off there. Switch the tab to `normal` when you need one.
- Negative: a repository's legitimate project settings (its own allow rules, its own hooks) do not apply at `full`.
- Negative: agents, commands and skills in the repository's `.claude` folder are not settings and still load; a
  skill or an agent can carry its own hooks. The sandbox and the guard still bound what they run.
- Negative: a repository that tracks `.claude/settings.local.json` gets only a warning, not a refusal.
