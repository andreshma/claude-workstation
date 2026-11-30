# shellcheck shell=bash disable=SC2034  # a library: the WSL_* variables are its output
# ws-level-state.sh — the protection level, profile, agent identity and solo expiry of the Claude a hook belongs to,
# read from a file the repository cannot change (A8). A repository's .claude/settings.json can carry an «env» block,
# and Claude Code hands it to every hook and MCP server it starts: WS_LEVEL, WS_PROFILE, WS_AGENT or WS_SOLO_UNTIL in
# the environment can therefore be the repository's, not the tab's. claude-resume, which every kit launcher runs,
# asks «tmux-level --mark-state» to write ~/.local/state/ws-level/<its pid> (0600, in a 0700 folder) from the
# environment the tab's shell gave it, before Claude starts; claude-resume then becomes Claude (exec) or waits for
# it, so that pid is Claude or its parent. A hook walks up its own process tree and takes the first ancestor that has
# a file whose recorded start time is that process's (a reused pid does not match). No process is started: /proc and
# the file are read with builtins, which keeps it cheap on every tool call.
# Usage: source it, then «ws_level_state» → 0 and WSL_LEVEL WSL_PROFILE WSL_AGENT WSL_SOLO_UNTIL WSL_PANE set, or 1
#        (no state: a Claude started by hand or by an older launcher; callers fall back to the environment).
# WS_LEVEL_STATE_DIR overrides the folder (tests).

# ws_proc_stat <pid> — REPLY_PPID and REPLY_START (field 22, the start time in clock ticks) of a process; 1 when gone.
ws_proc_stat() {
  local st="" rest IFS=$' \t\n'; local -a f
  { IFS= read -r st < "/proc/$1/stat"; } 2>/dev/null || return 1
  # No here-string and no subshell: this runs on every tool call (a here-string writes a temporary file, a
  # subshell forks). The fields after the command name are numbers and one state letter; globbing is off anyway.
  local -; set -f
  rest="${st##*) }"
  # shellcheck disable=SC2206  # word splitting of /proc/PID/stat is the point
  f=($rest)
  REPLY_PPID="${f[1]:-0}"; REPLY_START="${f[19]:-}"
  [[ "$REPLY_PPID" =~ ^[0-9]+$ && "$REPLY_START" =~ ^[0-9]+$ ]]
}

ws_level_state() {
  local d p=$$ n=0 f k v start ok st rest pp
  WSL_LEVEL="" WSL_PROFILE="" WSL_AGENT="" WSL_SOLO_UNTIL="" WSL_PANE=""
  d="${WS_LEVEL_STATE_DIR:-$HOME/.local/state/ws-level}"
  [[ -d "$d" ]] || return 1
  while (( p > 1 && n < 8 )); do   # a hook is 2-4 levels below Claude, an MCP server behind its wrappers 3-5
    # The parent pid only (field 4), by parameter expansion: the whole line is split only for a pid with a file.
    st=""; { IFS= read -r st < "/proc/$p/stat"; } 2>/dev/null || return 1
    rest="${st##*) }"; rest="${rest#* }"; pp="${rest%% *}"
    [[ -n "$pp" && "$pp" != *[!0-9]* ]] || return 1
    f="$d/$p"
    if [[ -f "$f" && -O "$f" ]] && ws_proc_stat "$p"; then
      start="" ok=1
      while IFS='=' read -r k v || [[ -n "$k" ]]; do
        case "$k" in
          start) start="$v" ;;
          level) [[ "$v" =~ ^(full|normal|bare|solo)?$ ]] && WSL_LEVEL="$v" || ok=0 ;;
          profile) [[ "$v" =~ ^([a-z0-9][a-z0-9_-]{0,31})?$ ]] && WSL_PROFILE="$v" || ok=0 ;;
          agent) [[ "$v" =~ ^([a-z0-9][a-z0-9_-]{0,31})?$ ]] && WSL_AGENT="$v" || ok=0 ;;
          solo_until) [[ "$v" =~ ^[0-9]*$ ]] && WSL_SOLO_UNTIL="$v" || ok=0 ;;
          pane) [[ "$v" =~ ^(%[0-9]+)?$ ]] && WSL_PANE="$v" ;;
        esac
      done < "$f"
      if (( ok )) && [[ "$start" == "$REPLY_START" ]]; then return 0; fi
      WSL_LEVEL="" WSL_PROFILE="" WSL_AGENT="" WSL_SOLO_UNTIL="" WSL_PANE=""
    fi
    p="$pp"; n=$((n + 1))
  done
  return 1
}
