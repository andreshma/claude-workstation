#!/usr/bin/env bash
#
# agent-readonly.sh — PreToolUse hook of the kit's read-only subagents (explorer, architect; WS-AI-016, owner decision
# D7). Declared in each agent's frontmatter (`hooks:`), so it runs only while that subagent works: the sub-agents docs
# give no per-agent permission rules, and a specifier in `tools` or `disallowedTools` cannot narrow Bash to some
# commands (code.claude.com/docs/en/sub-agents, «Restrict which tools a subagent can use»: an entry such as
# Bash(git push *) in disallowedTools removes the whole tool; the documented way to validate commands per agent is a
# PreToolUse hook in the frontmatter, «Database query validator»).
#   (default)  a shell command (Bash, Monitor, PowerShell: any tool input with a «command») must be a read: every
#              simple command in it is on the list below, with no redirection to a file, no $(…), `…` or <(…), no
#              variable assignment in front and no option that writes or runs something (find -delete/-exec, sed -i,
#              git -c, --output, --ext-diff…). Anything else is blocked (exit 2) with the reason.
#   --drafts   besides, Write is allowed only for a Markdown ADR draft under <project>/docs/adr/drafts/ (the project is
#              CLAUDE_PROJECT_DIR, else the session's cwd); the path is resolved first, so «..» or a link cannot leave it.
# The session's own hooks (guard.sh, the audit log), its deny and ask rules and its sandbox still apply on top: this
# hook only narrows. It fails closed: input it cannot read is blocked.
# Usage: PreToolUse hook (hook JSON on stdin, exit 2 blocks) · agent-readonly.sh [--drafts]
set -uo pipefail
drafts=0; [[ "${1:-}" == --drafts ]] && drafts=1
input="$(cat)"
deny() { printf 'BLOCKED (read-only agent, agent-readonly.sh): %s\n' "$1" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || deny "jq is missing: the action cannot be checked"
fields="$(jq -r '@sh "tool=\(.tool_name // "" | tostring) cmd=\(.tool_input.command // "" | tostring) path=\(.tool_input.file_path // .tool_input.notebook_path // "" | tostring) cwd=\(.cwd // "" | tostring)"' <<<"$input" 2>/dev/null)" \
  || deny "the action is not readable JSON"
tool="" cmd="" path="" cwd=""
eval "$fields"

# Write, Edit, NotebookEdit: only the architect's ADR drafts.
case "$tool" in
  Write|Edit|MultiEdit|NotebookEdit)
    (( drafts )) && [[ "$tool" == Write ]] || deny "this agent does not write files ($tool): it reports, the main session edits"
    base="${CLAUDE_PROJECT_DIR:-$cwd}"
    [[ "$base" == /* && "$path" == /* ]] || deny "Write needs an absolute path inside the project"
    root="$(realpath -m -- "$base/docs/adr/drafts")" && target="$(realpath -m -- "$path")" || deny "the path cannot be resolved"
    [[ "$target" == "$root"/*.md && "${target#"$root"/}" != */* ]] ||
      deny "the architect writes only ADR drafts: a .md file directly under ${root} (not $path)"
    exit 0 ;;
esac
[[ -n "$cmd" ]] || exit 0   # Read, Grep, Glob, WebFetch…: the agent's tool list already decides

# A shell command. Constructs that run or write something whatever the command is:
[[ "$cmd" == *'`'* || "$cmd" == *'$('* || "$cmd" == *'<('* || "$cmd" == *'>('* ]] &&
  deny "no command substitution: run the commands one by one"
# Redirections: only to /dev/null, and 2>&1.
rest="$(sed -E 's#[0-9]*>&[0-9]##g; s#(&|[0-9])?>>?[[:space:]]*/dev/null##g' <<<"$cmd")"
[[ "$rest" == *'>'* ]] && deny "no redirection to a file: this agent does not write"

# Simple commands: split on |, ||, &&, ; and new lines (the guard parses quotes; here a separator inside quotes only
# makes the check stricter).
ro_git='^(log|show|diff|status|blame|annotate|ls-files|ls-tree|rev-parse|rev-list|cat-file|describe|shortlog|grep|reflog|merge-base|name-rev|for-each-ref|show-ref|count-objects|whatchanged|cherry|range-diff|version|help)$'
while IFS= read -r seg; do
  read -ra w <<<"$seg"
  (( ${#w[@]} )) || continue
  [[ "${w[0]}" == *=* ]] && deny "no variable assignment in front of a command (${w[0]%%=*})"
  case "${w[0]}" in
    ls|cat|head|tail|wc|grep|egrep|fgrep|rg|file|stat|tree|du|df|pwd|echo|printf|which|type|basename|dirname|realpath|readlink|sort|uniq|cut|tr|diff|cmp|comm|nl|column|md5sum|sha1sum|sha256sum|jq|true|false|test|\[|whoami|id|uname|env|printenv|cd|tac|rev|fold|fmt|od|hexdump|strings)
      opts=" ${w[*]:1} "
      case "${w[0]}" in
        env) (( ${#w[@]} == 1 )) || deny "env runs another command: only a plain «env» listing is a read" ;;
        sort) [[ "$opts" =~ \ (-o|--output(=[^ ]*)?)\  ]] && deny "sort -o writes a file" ;;
        tree) [[ "$opts" =~ \ -o\  ]] && deny "tree -o writes a file" ;;
        rg) [[ "$opts" =~ \ --pre(-glob)?(=|\ ) ]] && deny "rg --pre runs a program on every file" ;;
        uniq) n=0; for a in "${w[@]:1}"; do [[ "$a" == -* ]] || n=$((n + 1)); done
              (( n <= 1 )) || deny "uniq with two file names writes the second one" ;;
      esac ;;
    find)
      [[ " ${w[*]} " =~ \ -(delete|exec|execdir|ok|okdir|fprint|fprint0|fprintf|fls)\  ]] && deny "find ${BASH_REMATCH[0]# } runs or writes: list with find, read with cat"
      ;;
    sed)
      [[ " ${w[*]} " =~ \ (-[a-zA-Z]*i[a-zA-Z]*|--in-place(=[^ ]*)?)\  ]] && deny "sed -i edits files"
      [[ " ${w[*]:1} " =~ [\'\"\;\ /}]([wWe])[\ \'\"] ]] && deny "a sed script with w or e writes a file or runs a command"
      ;;
    git)
      i=1
      while (( i < ${#w[@]} )); do
        case "${w[i]}" in
          -C) i=$((i + 2)) ;;
          --no-pager|--no-optional-locks|-P) i=$((i + 1)) ;;
          -c|--config-env*|--exec-path*|--git-dir*|--work-tree*) deny "git ${w[i]} changes what git runs: plain git only" ;;
          -*) i=$((i + 1)) ;;
          *) break ;;
        esac
      done
      sub="${w[i]:-}"
      case "$sub" in
        branch) [[ " ${w[*]:i+1} " =~ \ -(d|D|m|M|c|C|f|u)\ |\ --(delete|move|copy|force|set-upstream-to|unset-upstream|edit-description) ]] && deny "git branch ${BASH_REMATCH[0]# } changes branches" ;;
        tag) [[ " ${w[*]:i+1} " =~ \ -(l|-list|n[0-9]*)\  || ${#w[@]} -eq $((i + 1)) ]] || deny "git tag only lists here (git tag -l)" ;;
        remote) [[ "${w[*]:i+1}" == -v || ${#w[@]} -eq $((i + 1)) ]] || deny "git remote only lists here (git remote -v)" ;;
        config) [[ " ${w[*]:i+1} " =~ \ (--get|--get-all|--get-regexp|--list|-l)\  ]] || deny "git config only reads here (--get, --list)" ;;
        worktree|stash) [[ "${w[i+1]:-}" == list ]] || deny "git $sub only lists here" ;;
        *) [[ "$sub" =~ $ro_git ]] || deny "git ${sub:-?} is not a read: this agent runs log, show, diff, status, blame, grep…" ;;
      esac
      [[ " ${w[*]} " =~ \ (--output|--ext-diff|--open-files-in-pager|-O) ]] &&
        deny "git --output, --ext-diff or -O writes a file or runs a program"
      ;;
    *) deny "«${w[0]}» is not on this agent's read-only list (ls, cat, head, grep, rg, find, sed -n, git log/show/diff/status…)" ;;
  esac
done < <(sed -E 's/(\|\||&&|[|;&])/\n/g' <<<"$rest")
exit 0
