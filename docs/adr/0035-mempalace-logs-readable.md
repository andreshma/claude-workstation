# 0035. MemPalace's operational logs are readable inside the denied palace

- Status: Accepted
- Date: 2026-11-30

## Context and problem statement

Referred to in code and changelog as ADR-035. It narrows B-02 of the 360 review (4.1.0): the MemPalace palace
(`%UserProfile%\.mempalace`, `~/.mempalace`, `~/.local/share/mempalace`) is in `ws-credential-paths.txt`, so sandboxed
commands, the Read tool and `guard.sh` cannot read any of it. B-02 protects the drawers, the full-text index, the
knowledge graph, the backups, `config.json` (which can hold `embedding_api_key`) and the Hub token.

The same rule hid three logs that the owner's MemPalace operation depends on. On 2026-11-30, the first day of 4.1.0,
Claude could no longer check whether the weekly backup had run, whether saves still filed one source per session (the
duplicate-drawer incident of 2026-11-25..29 was found in `hook.log`) or whether the Hub was healthy. The owner had to
run PowerShell and paste the output, and asked for an exception that behaves the same at every level.

## Decision drivers

- B-02 stays for everything that holds memory content or a secret.
- The logs hold counts, source paths, timings, tool names and wing names, which the owner's own sessions already see.
- The kit's rule for exceptions: narrow, never a workaround, the same at every level (normal, full, solo, bare and
  in every profile).
- `guard.sh` and the sandbox read one list each and stay in step (WS-SEC-002).

## Considered options

- **A. A list of single files, read by the guard and mirrored in `sandbox.filesystem.allowRead`.** Exact files only;
  reads only. Costs a second list and its tests.
- **B. Take the palace out of the credential list and deny its sensitive parts one by one.** Simpler to read, but every
  new file MemPalace writes would be readable until someone lists it: it fails open.
- **C. Keep B-02 whole; the owner pastes the logs.** No risk added, but daily operation depends on copy and paste, which
  is what the owner rejected.

## Decision

Option A. `~/.local/lib/ws-credential-exceptions.txt` lists three files (a glob line for the Hub's per-palace folder):

- `/@WINHOME@/.mempalace/backups/backup.log`
- `/@WINHOME@/.mempalace/hook_state/hook.log`
- `/@WINHOME@/.mempalace/server/*/hub.log`

- **guard.sh:** a command word whose resolved path equals a listed file, as written, is not a credential read. The
  listed path is not resolved, so a link anywhere on it never matches. Writes to it, a recursive command on its folder,
  `..` out of it and every other file of the palace stay blocked.
- **Sandbox:** the same entries in `sandbox.filesystem.allowRead`, which takes precedence over `denyRead`. Normal and
  solo load `settings.json` and full copies it into its generated profile, so the sandbox lets the same three files
  through at each of them; bare has no sandbox and only the guard applies, with the same list. Each level's other
  read limits stay (full's project isolation, a custom profile's fence).
- **Managed install:** `install.sh --managed` also copies the list to `/etc/claude-code`; the root-owned guard reads
  both, like the credential list.
- The list is a protected path for the guard, so Claude cannot add to it.
- **Read deny rules (amended 2026-11-30, after the first install):** Claude Code applies a `Read(…)` deny rule to
  Bash reads of that path too (`tail`, `cat`), and a deny always wins over an allow. So the broad
  `Read(/@WINHOME@/.mempalace/**)` kept the logs unreadable after the guard and the sandbox let them through. It is
  replaced, in `settings.json` and in the managed template, by one rule per item that MemPalace keeps in the palace
  today: `palace/`, `daemon/` (with its token), `inbox/`, `locks/`, `wal/`, `config.json*`, the knowledge graph,
  hallways, entities and tunnels files, the backups' `palace-*` and model copies and `*.json`, the hook state files
  and the Hub's `token`, `*.json` and `hub.timed.log`. `~/.mempalace` and `~/.local/share/mempalace` keep their
  `/**` rules: they have no exception.
- In a command, write a log's path exactly (`server/<id>/hub.log`): the guard compares the word as written, so a glob
  in the command does not match the listed glob and is blocked.

## Consequences

- Positive: the backup, save and Hub checks run from Claude again, at every level, without the owner pasting output.
- Positive: `tests/hooks-settings.sh` keeps the list equal to `allowRead` and refuses an entry that is a folder, a
  credential store itself, outside every store or contains `..` or `**`. `tests/guard.sh` covers the reads that pass
  and the ones that stay blocked, including a link planted where a listed file should be.
- Negative: the logs reach the model provider and the transcript when Claude reads them. They name wings and source
  paths, so client names can appear; the owner accepted that, since the same sessions already see those names.
- Negative: one more list to maintain. A log that later starts carrying drawer text or a secret must leave the list.
- Negative: for the Windows palace the Read deny rules no longer cover a file MemPalace adds there in the future.
  The sandbox's `denyRead` and `guard.sh` still cover the whole folder (the guard also checks Read, Grep and Glob), so
  such a file is behind two layers instead of three until it gets its own rule. `tests/hooks-settings.sh` checks that
  every file MemPalace keeps there today is denied and that the three logs are not.
- Review: when MemPalace changes its log format, and in the next 360 review.
