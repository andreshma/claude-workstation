# shellcheck shell=bash disable=SC2034  # a library: the WSR_* variables are its output
# ws-repo.sh — the ONE repository key of the kit (H1, R27, ADR 0042). Which repository a folder belongs to, the same
# way for the OpenTelemetry attributes of a tab (claude-resume), the traces hook, the spend gate and ws-telemetry:
#   key       the origin remote, normalised: host/path, lowercased, no scheme, user, password, token, port, query,
#             fragment or «.git» (https://u:t@GitHub.com/Org/Repo.git and git@github.com:org/repo give one key,
#             github.com/org/repo; Azure DevOps HTTPS, SSH and visualstudio.com remotes give dev.azure.com/o/p/_git/r).
#             Without an origin remote: local/<name>-<8 hex of the main checkout's path>, so two remote-less repos
#             with the same folder name stay apart and no path is written. A folder outside git: dir/<name>-<hash>.
#   name      the last segment of the key (the repository's name): what the dashboard shows.
#   worktree  «.» in the main checkout, else the linked worktree's folder name (<repo>.wt/<x>, .claude/worktrees/<x>).
#   branch    the branch checked out now («» when detached), read from the worktree's HEAD file.
# Worktrees and subfolders of a repository give its key; a folder that no longer exists is resolved through the
# main checkout its path names (<repo>.wt/<x> or <repo>/.claude/worktrees/<x>), else it gets the local key of
# that path. Your home folder is never a repository here (dotfiles), as in Claude Code's own vcs.* attributes.
# Usage: source it, then «wsr_of DIR» → WSR_KEY WSR_NAME WSR_WORKTREE WSR_BRANCH WSR_TOP (always 0);
#        «wsr_url URL» → REPLY = the normalised remote or «» (not URL-shaped);
#        «wsr_otel_attrs DIR LEVEL» → REPLY = the OTEL_RESOURCE_ATTRIBUTES value for a Claude started in DIR.
#        Run as a command: «bash ws-repo.sh DIR...» prints «key<TAB>name<TAB>worktree<TAB>branch» per folder.
# git runs with GIT_OPTIONAL_LOCKS=0 and a 3 s limit (WS_REPO_GIT_TIMEOUT): a slow /mnt/c checkout falls back to
# the folder's key instead of holding a launch.

# wsr_url URL — REPLY = host/path of a remote URL, normalised as above, or «» for a local path or anything else.
wsr_url() {
  local u="${1:-}" host path auth
  REPLY=""
  u="${u#"${u%%[![:space:]]*}"}"; u="${u%"${u##*[![:space:]]}"}"
  u="${u%%#*}"; u="${u%%\?*}"
  if [[ "$u" =~ ^([A-Za-z][A-Za-z0-9+.-]*)://([^/]*)(/.*)?$ ]]; then
    case "${BASH_REMATCH[1],,}" in https|http|ssh|git|git+ssh|ssh+git) ;; *) return 0 ;; esac
    auth="${BASH_REMATCH[2]}"; path="${BASH_REMATCH[3]:-}"
    host="${auth##*@}"                                  # user, password or token before the last @: dropped
  elif [[ "$u" =~ ^([^/@:]+@)?([^/:]+):(.+)$ && "$u" != *://* ]]; then   # scp-like: [user@]host:path
    host="${BASH_REMATCH[2]}"; path="/${BASH_REMATCH[3]}"
  else
    return 0
  fi
  host="${host%%:*}"; host="${host,,}"; path="${path,,}"
  [[ ${#host} -gt 1 && "$host" == *[a-z0-9]* ]] || return 0   # not a Windows drive (C:/…)
  while [[ "$path" == */ ]]; do path="${path%/}"; done
  path="${path%.git}"; path="${path#/}"
  [[ -n "$path" ]] || return 0
  # Azure DevOps: one key for its HTTPS, SSH and old visualstudio.com forms.
  if [[ "$host" == ssh.dev.azure.com || "$host" == vs-ssh.visualstudio.com ]] && [[ "$path" =~ ^v3/([^/]+)/([^/]+)/([^/]+)$ ]]; then
    host=dev.azure.com; path="${BASH_REMATCH[1]}/${BASH_REMATCH[2]}/_git/${BASH_REMATCH[3]}"
  elif [[ "$host" =~ ^([a-z0-9-]+)\.visualstudio\.com$ ]]; then
    local org="${BASH_REMATCH[1]}"
    path="${path#defaultcollection/}"; host=dev.azure.com; path="$org/$path"
  fi
  REPLY="$host/$path"
  REPLY="${REPLY//[^a-z0-9._~\/+-]/}"
  while [[ "$REPLY" == *//* ]]; do REPLY="${REPLY//\/\//\/}"; done
}

# _wsr_hash TEXT — REPLY = 8 hex characters of its SHA-1 (names a remote-less repository without writing its path).
_wsr_hash() {
  REPLY="$(printf '%s' "$1" | sha1sum 2>/dev/null)"; REPLY="${REPLY:0:8}"
  [[ "$REPLY" =~ ^[0-9a-f]{8}$ ]] || REPLY=00000000
}

# _wsr_main PATH — REPLY = the main checkout a worktree path names (<repo>.wt/<x>…, <repo>/.claude/worktrees/<x>…),
# or the path itself.
_wsr_main() {
  local p="$1"
  if [[ "$p" == */.claude/worktrees/* ]]; then REPLY="${p%%/.claude/worktrees/*}"
  elif [[ "$p" =~ ^(.*[^/])\.wt(/.*)?$ ]]; then REPLY="${BASH_REMATCH[1]}"
  else REPLY="$p"; fi
}

# _wsr_local PATH [prefix] — WSR_KEY and WSR_NAME for a folder with no usable remote.
_wsr_local() {
  local p="${1%/}" pre="${2:-local}" n
  n="${p##*/}"; n="${n,,}"; n="${n//[^a-z0-9._+-]/-}"; [[ -n "$n" ]] || n=root
  _wsr_hash "$p"
  WSR_KEY="$pre/$n-$REPLY"; WSR_NAME="$n"
}

wsr_of() {
  local d="${1:-$PWD}" t="${WS_REPO_GIT_TIMEOUT:-3}" out top common gitdir url head main w
  local -a l=()
  WSR_KEY="" WSR_NAME="" WSR_WORKTREE="." WSR_BRANCH="" WSR_TOP=""
  d="${d%/}"; [[ -n "$d" ]] || d=/
  if [[ ! -d "$d" ]]; then
    _wsr_main "$d"
    if [[ "$REPLY" != "$d" && -d "$REPLY" ]]; then
      w="${d#"$REPLY"}"; w="${w#.wt}"; w="${w#/.claude/worktrees}"; w="${w#/}"; w="${w%%/*}"
      wsr_of "$REPLY"; WSR_WORKTREE="${w:-.}"; WSR_BRANCH=""; return 0
    fi
    _wsr_local "$REPLY"; return 0
  fi
  out="$(GIT_OPTIONAL_LOCKS=0 timeout "$t" git -C "$d" rev-parse --path-format=absolute --show-toplevel --git-common-dir \
          --git-dir 2>/dev/null)" || out=""
  mapfile -t l <<<"$out"
  top="${l[0]:-}" common="${l[1]:-}" gitdir="${l[2]:-}"
  if [[ -z "$top" || -z "$common" || "$top" == "$HOME" ]]; then _wsr_local "$d" dir; return 0; fi
  WSR_TOP="$top"
  # The main checkout: the folder that holds the common .git (a bare repository's own folder, without «.git»).
  if [[ "$common" == */.git ]]; then main="${common%/.git}"; else main="${common%.git}"; main="${main%/}"; fi
  [[ "$top" != "$main" ]] && WSR_WORKTREE="${top##*/}"
  if [[ -r "$gitdir/HEAD" ]]; then
    { IFS= read -r head < "$gitdir/HEAD"; } 2>/dev/null || head=""
    [[ "$head" == "ref: refs/heads/"* ]] && WSR_BRANCH="${head#ref: refs/heads/}"
  fi
  url="$(GIT_OPTIONAL_LOCKS=0 timeout "$t" git -C "$d" config --get remote.origin.url 2>/dev/null)" || url=""
  wsr_url "$url"
  if [[ -n "$REPLY" ]]; then WSR_KEY="$REPLY"; WSR_NAME="${REPLY##*/}"
  else _wsr_local "$main"; fi
  return 0
}

# _wsr_enc VALUE — REPLY = VALUE percent-encoded for OTEL_RESOURCE_ATTRIBUTES (only [A-Za-z0-9._~/:+-] stay as they
# are: no space, comma, semicolon, quote, backslash, «=» or «%» reaches Claude Code unencoded).
_wsr_enc() {
  local s="$1" i c out="" LC_ALL=C
  for (( i = 0; i < ${#s}; i++ )); do
    c="${s:i:1}"
    if [[ "$c" == [A-Za-z0-9._~/:+-] ]]; then out+="$c"; else printf -v c '%%%02X' "'$c"; out+="$c"; fi
  done
  REPLY="$out"
}

# wsr_otel_attrs DIR LEVEL — REPLY = the OTEL_RESOURCE_ATTRIBUTES value for a Claude started in DIR at LEVEL: the
# kit's ws.* keys (repository, worktree, branch at start, profile, level, agent identity, tmux pane) after the keys you
# set yourself (OTEL_RESOURCE_ATTRIBUTES in the environment), with any ws.* key of yours replaced. Values that do not
# look right are left out, never guessed. Claude Code adds session.id and, with OTEL_METRICS_INCLUDE_REPOSITORY, the
# vcs.* keys of the origin remote (code.claude.com/docs/en/monitoring-usage).
wsr_otel_attrs() {
  local d="${1:-$PWD}" lv="${2:-}" prof="${WS_PROFILE:-}" ag="${WS_AGENT:-}" pane="${TMUX_PANE:-}" kv out="" k
  local re='^[a-z0-9][a-z0-9_-]{0,31}$'
  local -a own=() pairs=()
  if ! [[ "$prof" =~ $re ]]; then
    case "${CLAUDE_CONFIG_DIR:-}" in
      ""|"$HOME/.claude") prof=work ;; "$HOME/.claude-personal") prof=personal ;;
      "$HOME/.claude-profiles/"*) prof="${CLAUDE_CONFIG_DIR#"$HOME/.claude-profiles/"}" ;; *) prof="" ;;
    esac
    [[ "$prof" =~ $re ]] || prof=""
  fi
  [[ "$lv" =~ ^(full|normal|bare|solo)$ ]] || lv=""
  [[ "$ag" =~ $re && "$ag" != none ]] || ag=""
  [[ "$pane" =~ ^%[0-9]+$ ]] || pane=""
  wsr_of "$d"
  pairs=("ws.repo=$WSR_KEY" "ws.repo.name=$WSR_NAME" "ws.worktree=$WSR_WORKTREE" "ws.branch=${WSR_BRANCH:0:120}"
         "ws.profile=$prof" "ws.level=$lv" "ws.agent=$ag" "ws.tab=$pane")
  IFS=',' read -ra own <<<"${OTEL_RESOURCE_ATTRIBUTES:-}"
  for kv in "${own[@]}"; do
    k="${kv%%=*}"; k="${k//[[:space:]]/}"
    [[ -n "$k" && "$kv" == *=* && "$k" != ws.* ]] && out+="${out:+,}$k=${kv#*=}"
  done
  for kv in "${pairs[@]}"; do
    [[ -n "${kv#*=}" ]] || continue
    _wsr_enc "${kv#*=}"; out+="${out:+,}${kv%%=*}=$REPLY"
  done
  REPLY="$out"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  for d in "${@:-$PWD}"; do
    wsr_of "$d"; printf '%s\t%s\t%s\t%s\n' "$WSR_KEY" "$WSR_NAME" "$WSR_WORKTREE" "$WSR_BRANCH"
  done
fi
