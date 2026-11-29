# 0031. A «work» view in the finder: one row per project, built from cached data only

- Status: Accepted
- Date: 2026-11-29

## Context and problem statement

Referred to in code and changelog as ADR-031. The owner wants to reach current and recent work fast, see at a glance
which projects are active or recent, and run the usual commands on a project from one place.

The finder (`tmux-find`, Ctrl+b f, Alt+s) had four views, all of them per tab or per conversation: «all» lists every
tab, «active» the busy ones, «favorites» folders, «recent» conversations. None answers "what am I working on": a
repository with three worktrees open in four tabs and ten conversations shows up as fourteen unrelated rows, and a
project with no tab is only reachable through «recent» or «favorites». Running its tests, lazygit or `gh pr checks`
meant opening a tab first.

The list is redrawn on every action (fzf is reopened) and with Ctrl+R, so it has to be fast with ~30 tabs and ~200
recent conversations, and its columns must not move between refreshes (the problem ADR-029 fixed in the status bar).
Project names come from folder names, which are untrusted text: a name with quotes, `;`, `$(…)` or `#{…}` must never
become tmux or shell syntax (WS-SEC-028). While building this view, `tmux-open` and `tmux-recent --open` were found to
pass the folder to tmux's `-c` and `-n`, which tmux expands as formats: a folder named `#(cmd)` ran `cmd`.

## Decision drivers

- One row per project: a git repository root, with its worktrees grouped under the main repository.
- Waiting for you first, then running, then by last activity; fixed-width columns.
- `--list work` under ~300 ms with 30 tabs and 200 conversations; no process per row; never a network call while
  listing (CI and PR marks only from what is cached).
- Actions run in a popup or a new tab, never typed into a Claude pane; nothing destructive; nothing that logs in.
- Reuse what exists: `tmux-open --dir` (profile pins), `tmux-recent` (its conversation cache), `ws-profile`
  (`tab`, `project`), `@cbranch` and tmux-branch's cache, the finder's preview and keys.

## Considered options

- **A. A new view inside tmux-find, data in bash, one Python start.** The tab list from one `tmux list-windows`, the
  conversations from one `tmux-recent --projects` (its per-file cache), favorites and pins read as files, the repo
  root and branch read from `.git` files with the `read` builtin; one awk formats the row. Fast and dependency-free;
  the grouping logic is a little bash that must follow git's worktree layout.
- **B. A Python provider (like tmux-recent) that does everything.** Simpler to write; but it would run `git` per
  folder to find the root and the branch (tens of processes per list, or a cache to invalidate), and duplicates what
  the bash side of the finder already knows about tabs.
- **C. A separate picker (`tmux-work`).** Free of the finder's row contract; but a fifth popup and a fifth set of keys
  for the same tabs and conversations, which the finder was created to merge (it replaced `tmux-pick`).
- Actions as **fzf sub-list** or **tmux `display-menu`**: the finder already runs inside a popup of the popup server
  (`tmux-popup-run`); a `display-menu` would open on the outer client behind it, and its command strings are parsed by
  tmux, the very place where untrusted names become syntax. An fzf sub-list stays in the popup and passes the
  selection as data.

## Decision

Option A, with the actions as an fzf sub-list (Alt+Enter).

- `work` is the first view of the Tab cycle and the default of `tmux-find` (Ctrl+b f, Alt+s); Alt+1…Alt+5 are work,
  all, active, favorites, recent. The other views and keys are unchanged.
- A project is the folder's git root, read from `.git`: a directory is a repo; a `.git` file pointing into
  `<main>/.git/worktrees/<name>` is a worktree of `<main>` (relative `gitdir:` paths are normalised). A folder in no
  repo is its own project. Sources: open tabs, the latest conversation per folder of the last `--work-days` (14),
  favorites and the folders of `~/.config/ws-profiles/projects.conf`.
- Order: a tab waiting for you (approve, question, your turn, API error), then running (thinking, tool, compacting),
  then by last activity (tab activity, conversation time; for a project with neither, the mtime of `.git/index`).
- Columns, in screen columns: level icon (2: 🔒 full · 🔐 normal · 🔓 bare · ⚡ solo, blank without a tab) · profile
  label (8: the tab's, else the pinned profile's) · project (20) · branch (16, from that folder's HEAD) · Claude state
  (12) · PR/CI (10: the tab's `@cbranch`, else tmux-branch's cache file when younger than an hour) · age (4). The
  formatter decodes UTF-8 itself under `LC_ALL=C` with the width table of `tmux-fit`, so emoji and CJK count two
  columns with mawk or gawk; it cuts with «…» and turns control characters into `?`.
- The row keeps the finder's contract (`<ref><TAB>text`, the ref a `tab:`, `conv:` or `dir:` one, so the preview,
  Ctrl+S, Alt+Y/N and Ctrl+O work as before) and adds three hidden fields: root, the folder to act in (the tab's
  folder, else the latest conversation's, else the root) and the latest conversation.
- Enter: the tab, or `tmux-open --dir <folder>` (pins honoured; its `claude-resume` continues that folder's latest
  conversation). Alt+Enter: go/open · resume the latest conversation (`tmux-recent --open`) · new Claude
  (`tmux-open --dir … --new`) · new Claude with another profile (`tmux-open --dir … --profile NAME`, which runs
  `ws-profile tab` on the new tab's fresh shell: a switch, never a login) · lazygit · tests (`./ws-test`, `npm test`,
  pytest, `make test` or `tests/run.sh`, found in the folder or the root) · the commit gate on what is staged
  (`ws-gate pre-commit`, read-only; not run when it would log an opt-out) · `gh pr checks` (the one action that uses
  the network, because it is asked for) · `code` · pin a profile (`ws-profile project`). Lazygit, tests, gate and
  checks run in the finder's popup with the folder as their working directory, then wait for a key.
- Every path and name reaches tmux and the shell as an argument. `tmux-open` and `tmux-recent` now double every `#`
  in the values they give to `-c` and `-n`, so a folder name stays literal.
- `WS_FIND_DRY=1` prints each command shell-quoted instead of running it; `WS_FIND_SRC_WTABS`, `WS_FIND_SRC_CONVS` and
  `WS_FIND_NOW` replace the sources and the clock for tests (`tests/find-work.sh`).

## Consequences

- Positive: one row per project with its state, branch, CI and age; the projects without a tab are one Enter away and
  resume their conversation; the common commands are two keys away and never typed into Claude. The list takes ~85 ms
  with 31 tabs and 200 conversations (one Python start, a handful of processes). A folder named `#(cmd)` no longer
  runs `cmd` when opened from the finder or from `tmux-recent`.
- Negative: the root and branch logic reads git's on-disk layout instead of asking git; a layout git changes would need
  a change here (the tests write that layout by hand). Projects whose remote URL is rewritten by `url.insteadOf` get no
  CI mark without a tab (tmux-branch's cache key uses the rewritten URL). Conversations of isolated profiles (their own
  store) are not read, as in the recent view. The kit has no dry mode for the commit gate: `ws-gate pre-commit` is the
  closest read-only check, and it is withheld when `ws.gate.allowNoGitleaks` would log an opt-out.
