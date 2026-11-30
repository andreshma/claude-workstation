# 0038. Auto-allow inside the sandbox at normal and full, with explicit asks

- Status: Accepted
- Date: 2026-11-30

## Context and problem statement

Referred to in code and changelog as ADR-038. Since Claude Code 2.1.324 `sandbox.autoAllowBashIfSandboxed` defaults to
`false`, so at `normal` and `full` every command that runs inside the sandbox asks (A18). The prompts carry little
information: the sandbox already decides what such a command can read, write and reach. The owner chose to turn
auto-allow on at `normal` and `full` once a repository could no longer loosen the sandbox (owner decision D8, after the
4.1.0 hotfix made it admin-required at every level but bare, A2).

Turning it on removes the blanket prompt that some categories relied on without saying so. Per the sandboxing docs
(code.claude.com/docs/en/sandboxing, «Auto-allow mode», read 2026-11-30): a command that runs outside the sandbox
(`excludedCommands`) still goes through the permission flow; Bash deny rules still block; content-scoped ask rules such
as `Bash(git push *)` still prompt, even for sandboxed commands; a bare `Bash` ask rule is skipped for sandboxed
commands. At `full` nothing is excluded, so `git push`, `az`, `gh` or `npm publish` would run without a prompt (inside
the sandbox, but `github.com` and `registry.npmjs.org` are in its allow list, and a token can be typed into a command:
A9).

Two over-restrictions add to the fatigue: `Bash(git add .*)` and `Bash(*.exe*)` ask for `git add .gitignore` and
`ls notes.exe.md` (A17), and solo turns every excluded command into an ask, so `gh pr view` and `az account show`, which
the allow list lets through elsewhere, ask in solo (A19).

## Decision drivers

- Fewer prompts where the sandbox already bounds the command (D8).
- What leaves the machine, mutates a cloud, publishes a package or destroys local work keeps asking, at every level
  but `bare`, because a rule says so, not because of a default.
- Nothing a repository writes can loosen it: the values travel in the `--settings` profile `tmux-level` generates.
- Solo stays unattended: it must not stop to ask before deleting its own build folder.

## Considered options

1. Keep auto-allow off (today). Safe, and the fatigue the review measured stays.
2. Auto-allow through `normal-adds.json` only. A user file, and `full` would not get it.
3. **Auto-allow in the profiles `tmux-level` generates for `normal` and `full`, plus explicit content-scoped asks for
   what used to rely on the blanket prompt (chosen).**
4. Auto-allow, and rely on the sandbox for everything. Leaves push and publish without a prompt at `full`.

## Decision

- `normal` and `full` profiles: `sandbox.autoAllowBashIfSandboxed: true`, next to `allowUnsandboxedCommands: false`.
- Both also ask for `git push` (and `git -C … push`, `git -c … push`), recursive `rm`, `find … -delete`,
  `git reset --hard`, `git clean`, `git checkout -- …`, `git stash drop|clear` and `git branch -D` (`LEVEL_ASKS`).
- `full` also asks for normal's excluded commands, which run inside its sandbox, with the same list solo uses.
- The base `settings.json` asks for `npm|pnpm|yarn publish`, `cargo publish`, `dotnet nuget push`, `nuget push`,
  `twine upload`, `poetry publish`, `uv publish` and `gem push` (A9): normal, full and solo.
- Exact patterns for A17: `git add .`, `git add ./`, `git add :/` (alone or with more arguments), and `*.exe`,
  `*.exe …`, a quoted `….exe"`.
- The ask list built from normal's excluded commands (solo and its variants, and now full) leaves out what only reads
  (A19): `docker ps|images|logs|inspect|version|info`, `docker compose ps|logs`, `git ls-remote`, `obsidian-ro`. `az *`
  and `gh *` become the subcommands that change something, reveal a secret or call an arbitrary API (`az * create*`,
  `az * get-access-token*`, `az rest*`, `gh api*`, `gh * merge*`, `gh secret*`…). Every other tool still asks for
  everything.
- Solo does not get `LEVEL_ASKS`: unattended work deletes its build folders.

## Consequences

- Good: a sandboxed `ls`, `npm test` or `cargo build` no longer asks at normal or full. Checked against Claude Code
  2.1.332 through a local fake API: `ls`, a write inside the project, `git add .gitignore` and `ls notes.exe.md` ran
  without a prompt; `git add .`, `rm -rf build`, `npm publish`, `git push`, `cmd.exe` and `az group delete` asked; in
  solo `gh pr view` ran and `rm -rf build` ran without asking.
- Good: push, publish, the credentialed CLIs at full, recursive `rm` and `git reset --hard` ask at every level but bare
  because a rule says so.
- Bad: the `az`/`gh` ask list in solo and full is a list of verbs: a subcommand that changes something under an
  unlisted verb is left to the auto-mode classifier (solo) or to the sandbox (full, where those CLIs have no
  credentials). `kubectl`, `helm`, `terraform`, `aws`, `azd` and the database clients still ask for everything.
- Bad: `rm -rf node_modules` asks at normal and full where the sandbox would have contained it. If it proves noisy, the
  owner drops that rule from `LEVEL_ASKS` in `tmux-level`.
- Neutral: a repository can still set `autoAllowBashIfSandboxed` (the docs say that key and deny entries still apply
  from a repository under an admin-required sandbox); turning it on adds nothing now, turning it off only adds prompts.

## Related decision: the level comes from a state file, and solo ends inside the session (A8, A10)

With fewer prompts, more rests on the hooks knowing the tab's real level, identity and solo expiry. A repository's
`.claude/settings.json` can set `WS_LEVEL`, `WS_PROFILE`, `WS_AGENT` or `WS_SOLO_UNTIL` through its `env` block, and
Claude Code hands it to every hook and MCP server (A8); solo's expiry only worked if tmux-watch ran and the restart
succeeded (A10).

- Considered: a pre-flight in `claude-resume` that refuses a repository whose `env` block names those keys (the
  review's proposal). It blocks legitimate `env` blocks and still trusts a variable afterwards.
- Chosen: `claude-resume`, which every kit launcher runs, calls `tmux-level --mark-state`, which writes
  `~/.local/state/ws-level/<pid of claude-resume>` (0600, folder 0700) from the environment the tab's shell gave it,
  with the pane and the process start time. It refuses from inside Claude (`CLAUDECODE`) or when its caller is not
  `claude-resume`. `claude-resume` then becomes Claude or waits for it. The guard (`WS_AGENT`, `WS_PROFILE`), the MCP
  filter (level, profile) and `ws-runtime-gate.sh` (solo expiry) walk up their process tree to the first ancestor with
  a file whose start time matches, and fall back to the environment when there is none (a `claude` typed by hand).
  The guard protects the folder.
- Solo: the launch carries `WS_SOLO_UNTIL=<epoch>`; after it `ws-runtime-gate.sh` holds every prompt and tool except
  `/exit`. tmux-watch marks its attempt (`@csolo_expiring`) instead of clearing the expiry, and tries again a minute
  later; `tmux-solo normal` clears the solo marks only after the restart worked.
- Cost: a few reads of `/proc` per hook call, no process started.

## Revisit

When Claude Code ships per-level permission profiles, or a sandbox-aware ask that can name subcommands.
