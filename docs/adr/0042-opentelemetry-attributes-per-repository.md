# 0042. OpenTelemetry attributes per repository, set where each tab's Claude starts

- Status: Accepted
- Date: 2026-12-01

## Context and problem statement

Referred to in code and changelog as ADR-042. It extends the local collector of
[0014](0014-local-opentelemetry-collector.md) and the per-tab profiles of [0021](0021-per-tab-profiles.md). Owner
request R27: metric capture must be complete and correct per repository.

The 360 review of the telemetry (findings H1 to H15) found that per-repository attribution was the weakest part. The
kit's «project» was the basename of the session's folder in `ws-telemetry`, the traces hook and the spend gate (H1):
a linked worktree (`<repo>.wt/<x>`, `.claude/worktrees/<x>`) or a subfolder became a project of its own, which also
let it escape a hard budget, and two clients' repositories with the same folder name merged. Claude Code already
exported `vcs.*` attributes (`OTEL_METRICS_INCLUDE_REPOSITORY=true`), but nothing read them, and no signal said which
profile, level, agent identity, tab or worktree it came from (H10, H11).

Claude Code documents what a launcher can add (code.claude.com/docs/en/monitoring-usage, read 2026-11-30):

- `OTEL_RESOURCE_ATTRIBUTES` (Multi-team organization support): comma-separated `key=value` pairs, US-ASCII without
  spaces, commas, semicolons, quotes or backslashes, other characters percent-encoded. The keys go in the OTLP
  resource block and on every metric datapoint and event (`OTEL_METRICS_INCLUDE_RESOURCE_ATTRIBUTES`, default
  true). Custom keys never override standard attributes such as `session.id`, except the `vcs.*` keys.
- `OTEL_METRICS_INCLUDE_REPOSITORY` (Repository attributes): `vcs.repository.url.full`, `vcs.owner.name`,
  `vcs.repository.name`, `vcs.provider.name`, derived once per session from the `origin` remote, lowercased, with no
  credentials, query or fragment; omitted without an `origin` remote or when the only repository is the home folder.
  Anthropic's own telemetry drops every `vcs.*` key.
- Standard attributes: `session.id` (`OTEL_METRICS_INCLUDE_SESSION_ID`, default true), `organization.id`,
  `terminal.type`; on events `agent_id` and `parent_agent_id`; on API events `agent.name` and `query_source`.
- `OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE` (default `delta`).
- `ttft_ms` is an attribute of the `claude_code.llm_request` span; `subagent_completed.total_tokens` covers only the
  subagent's final request.
- `vcs.ref.head.name` appears only on a `tool_result` for a `git commit`, with `OTEL_LOG_TOOL_DETAILS=1`.

The settings reference (code.claude.com/docs/en/settings-reference, «How `env` values interact with your shell» and
«Variables Claude Code ignores in `env`») adds two facts that shape the design: a settings file's `env` value
overwrites the variable exported in the shell, and `OTEL_RESOURCE_ATTRIBUTES` is not among the variables project and
local settings are barred from setting. A repository's `.claude/settings.json` that sets it (a common way for a team
to tag its own telemetry) would therefore replace the tab's value; a `--settings` file outranks project and local
settings. `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` (code.claude.com/docs/en/env-vars) stops Anthropic-bound
telemetry, error reports and auto-update, not the user's own OTel exporters.

## Decision drivers

- One repository key everywhere: the attributes, the traces, the transcripts, the budgets and the spend gate.
- No credentials or paths in telemetry: a remote's user, password or token never reaches an attribute; a remote-less
  repository is named without its path.
- The attributes must be right per tab and per worktree, and a repository must not be able to replace them.
- D19: the Azure collector is shared; the machine keeps only the local `ws-otel`, on 127.0.0.1, with no new exporter.
- D18: a client profile's tab sends Anthropic no non-essential traffic; the owner's own OTel export variables stay as
  they are.
- No prompt text, file contents or secrets in telemetry; the collector's `<private>` and secret redaction stays.

## Considered options

- **A. Rely on Claude Code's `vcs.*` alone.** Nothing to maintain. But no attribute for a repository without an
  `origin` remote, none for worktree, branch, profile, level, agent or tab, and the transcripts, traces and gate
  keep the folder name.
- **B. Export `OTEL_RESOURCE_ATTRIBUTES` in the launcher's environment only.** One line in `claude-resume`. A
  repository's project settings that set the variable replace it silently.
- **C. A shared repository key, set by the launcher both in the environment and in a per-Claude copy of its
  `--settings` file (chosen).** The copy outranks project and local settings; the key comes from one library.
- **D. Have the collector derive the repository from `workspace.host_paths` or the session's folder.** The collector
  would need the paths it is designed not to store, and it cannot tell profile, level or agent.

## Decision

Option C.

- `~/.local/lib/ws-repo.sh` is the one repository key: the `origin` remote normalised to `host/path` (lowercased; no
  scheme, user, password, token, port, query, fragment or `.git`; Azure DevOps HTTPS, SSH and `visualstudio.com`
  remotes give one `dev.azure.com/<org>/<project>/_git/<repo>` key), else `local/<name>-<8 hex of the main
  checkout's path>`, else `dir/<name>-<hash>` outside git. Worktrees and subfolders give their repository's key; a
  folder that no longer exists is resolved through the main checkout its path names. The home folder is never a
  repository. git runs with `GIT_OPTIONAL_LOCKS=0` and a time limit. `guard.sh` and the deny floor protect it like
  `ws-level-state.sh`, since the spend gate sources it.
- `claude-resume` (every kit launcher: tabs, `tmux-level`, `tmux-solo`, `ws-profile tab`) sets
  `OTEL_RESOURCE_ATTRIBUTES` with `ws.repo`, `ws.repo.name`, `ws.worktree` (`.` for the main checkout), `ws.branch` (at
  start), `ws.profile`, `ws.level`, `ws.agent` and `ws.tab` (the tmux pane), percent-encoded, after any keys the owner
  set himself (a `ws.*` key of his is replaced). `tmux-level --session-settings` writes the tab's `--settings` file with
  that `env` value to `~/.config/claude-levels/session/<pid>.json` (0600; the folder is a hard-protected location of
  `guard.sh`; files of finished processes are removed at the next start). The fenced copy of a client profile is the
  base, so `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` stays; no exporter, endpoint or content switch is added.
- `vcs.*` from Claude Code stays on and is not overridden: readers use `ws.repo` and fall back to
  `vcs.repository.url.full` for a Claude started by hand.
- `ws-telemetry` keys transcript turns by repository (cache v7: the first build re-reads every transcript once) and
  labels them with the repository's name, `owner/name` when two repositories share a name; traces carry `repo` and
  `worktree`; a `budgets.conf` line may name a repository's full key; the spend gate matches name or key. The OTel
  summary gets a per-repository table (cost from Claude Code's `cost_usd`, tokens, cache hit, errors, refusals,
  approvals, active time, lines, commits, PRs, sessions, profiles, worktrees), in the dashboard and `ws-report`.
- Other findings fixed with it: time to first token is read from the `llm_request` span (H7); subagent tokens add
  up every `api_request` of the type (H9); temporality pinned to `delta`, which the readers' sums assume (H15);
  retention runs daily and a daily byte cap answers 507 (`WS_OTEL_MAX_DAY_MB`, H12, H13).

## Consequences

- Positive: every metric, event and span from a kit-launched Claude names its repository, worktree, branch at start,
  profile, level, agent identity, tab and session; worktrees and subfolders no longer split a repository or slip past
  its hard budget; same-named repositories of different owners stay apart; no credential from a remote reaches
  telemetry.
- Negative: `ws.branch` is the branch when Claude started; a later checkout inside the session is not reflected
  (Claude Code reports the branch of each `git commit` itself). A Claude typed by hand gets only Claude Code's `vcs.*`.
  The launcher runs two git commands (3 s limit each) before Claude starts; on a slow `/mnt/c` checkout that can add
  a few seconds, and a timeout falls back to the folder's key (the hooks use 1 s). `OTEL_RESOURCE_ATTRIBUTES` also
  reaches the processes Claude starts, so another OTel-instrumented program run from Claude carries the `ws.*` keys.
  Managed settings that set `OTEL_RESOURCE_ATTRIBUTES` win over the tab's value. The monitoring docs do not say
  whether Anthropic's own telemetry receives custom resource keys; the values are chosen to be no more revealing than
  `vcs.*` (no paths, no user names), and client tabs send Anthropic no telemetry at all (D18).
- Already fixed before this record (4.0.x, commit ad93aae): H4, H5, H6 and H8.
- Left open: H2 (transcripts of isolated profiles) waits for an owner decision on whether client work may feed the
  shared dashboard and the Telegram weekly report (D6, ADR 0021); their OTel signals already arrive, tagged
  `ws.profile`. H3 (the price table) is a separate change that needs a verified price list; the per-repository table
  uses Claude Code's own `cost_usd`. H14 (resources of the whole process tree, history per tab) needs a sampler
  redesign. H10's ws-traces part is covered by `repo` and `worktree` in each trace and the join on `session`.
