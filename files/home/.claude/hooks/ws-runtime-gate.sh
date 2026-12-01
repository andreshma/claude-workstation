#!/usr/bin/env bash
#
# ws-runtime-gate.sh — UserPromptSubmit and PreToolUse hook: holds every Claude while an emergency stop or a hard
# spend limit is in force, and a solo tab once its time is up. Exit 2 blocks the prompt or the tool and tells the reason (to you or to Claude).
#   stop-all  ~/.local/state/ws-stop-all exists (written by ws-stop-all, WS-AI-025): nothing runs in any tab until you
#             run «ws-stop-all --clear» in a terminal.
#   budget    ~/.local/state/ws-budget-over (written by «ws-telemetry build» when budgets.conf has hard=1, WS-AI-019)
#             lists the projects at or over 100 % of their monthly budget; «(total)» stands for every project. Work in
#             those projects is held until «ws-telemetry budgets --override <project> [hours]». With
#             «per-session=USD» in budgets.conf, a single session over that cap is held too (its own row, matched by
#             session_id), whatever its project; the same override, with the project, lets it go on.
#   solo      this tab's solo mode ended (WS_SOLO_UNTIL in its level state, A10): held until it is back at normal.
# Failure mode: the hook is registered with «onFailure: block» (user settings and the managed drop-in), so a gate that
# times out, crashes or is missing holds the prompt or the tool instead of letting it through. The stop marker blocks
# with or without jq. The budget gate fails OPEN: a missing, unreadable or stale flag (older than 2 hours: the
# dashboard stopped updating) lets work continue, because it cannot know the spend.
# The project is the repository of the session's cwd (~/.local/lib/ws-repo.sh, ADR 0042): its name, or its full key
# (github.com/org/repo) when budgets.conf names it so, the same keys ws-telemetry uses. Worktrees and subfolders count
# for their repository; without the library, the folder name.
# Every hold is recorded as an audit «held» event, not «blocked» or «denied»: ws-anomaly counts guard blocks, denied
# permissions and sandbox hits as signs of probing, and a hold is your own switch, not something the agent tried.
# Usage: called by Claude Code with the hook JSON on stdin · WS_STATE_DIR overrides ~/.local/state, WS_NOW the clock
#        (tests).
set -uo pipefail
ST="${WS_STATE_DIR:-$HOME/.local/state}"
STOP="$ST/ws-stop-all" OVER="$ST/ws-budget-over" OVR="$ST/ws-budget-override"
# Solo expiry (A10): a solo tab carries its end (WS_SOLO_UNTIL, set by tmux-solo and recorded by claude-resume in the
# tab's level state, ws-level-state.sh). After it, everything is held here until the tab is back at normal, whether or
# not tmux-watch managed to restart it. The level state wins over the environment, which a repository can set; without
# a state (a Claude started by hand) the environment counts. Builtins only.
solo_until=""
if [[ -r "$HOME/.local/lib/ws-level-state.sh" ]] && . "$HOME/.local/lib/ws-level-state.sh" && ws_level_state; then
  [[ "$WSL_LEVEL" == solo ]] && solo_until="$WSL_SOLO_UNTIL"
elif [[ "${WS_SOLO_UNTIL:-}" =~ ^[0-9]{1,12}$ ]]; then
  solo_until="$WS_SOLO_UNTIL"
fi
expired=0; [[ -n "$solo_until" ]] && (( ${WS_NOW:-$EPOCHSECONDS} >= solo_until )) && expired=1
# Fast path, the usual case: no process is started (stdin is drained with a builtin so the writer gets no EPIPE).
[[ -e "$STOP" || -e "$OVER" ]] || (( expired )) || { IFS= read -r -d '' _ || true; exit 0; }
input="$(cat)"
audit() { "$HOME/.claude/hooks/audit.sh" held "$1" <<<"$input" >/dev/null 2>&1; }

if (( expired )); then
  # /exit and /quit still pass: the return to normal closes Claude with them.
  grep -qE '"prompt"[[:space:]]*:[[:space:]]*"[[:space:]]*/(exit|quit)[[:space:]]*"' <<<"$input" && exit 0
  audit "solo expired"
  printf 'BLOCKED: solo mode on this tab ended at %(%H:%M)T. Do nothing else and wait: the tab goes back to the ' "$solo_until" >&2
  printf 'normal level on its own (tmux-watch), or the user runs «tmux-solo normal» or Menu → Claude → Protection.\n' >&2
  exit 2
fi

if [[ -e "$STOP" ]]; then
  # /exit and /quit still pass: ws-stop-all closes the tabs with them.
  grep -qE '"prompt"[[:space:]]*:[[:space:]]*"[[:space:]]*/(exit|quit)[[:space:]]*"' <<<"$input" && exit 0
  since="$(sed -n 's/^ts=//p' "$STOP" 2>/dev/null | head -1)"
  audit "stop-all switch"
  printf 'BLOCKED: the emergency stop is on (ws-stop-all%s). Do nothing else and wait: the user resumes with ' \
    "${since:+ since $since}" >&2
  printf '«ws-stop-all --clear» in a terminal.\n' >&2
  exit 2
fi

command -v jq >/dev/null || exit 0
(( $(date +%s) - $(stat -c %Y "$OVER" 2>/dev/null || echo 0) <= 7200 )) || exit 0
cwd="$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)"; proj="${cwd%/}"; proj="${proj##*/}"
[[ -n "$proj" ]] || exit 0
# The repository, not the folder (H1, ADR 0042): a worktree or a subfolder is its repository's project, and a
# budget line can name the repository's full key (github.com/org/repo) to tell same-named repositories apart.
repo=""
if [[ -r "$HOME/.local/lib/ws-repo.sh" ]] && . "$HOME/.local/lib/ws-repo.sh"; then
  # 1 s per git call: the hook has 5 s and blocks when it runs out; a git that does not answer leaves the folder name.
  WS_REPO_GIT_TIMEOUT=1 wsr_of "$cwd"; proj="${WSR_NAME:-$proj}"; repo="$WSR_KEY"
fi
sid="$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)"
hit="$(jq -r --arg p "$proj" --arg r "${repo:-none}" --arg s "${sid:-none}" '[.over[]? | select((.session // "") == $s
    or ((.session // "") == "" and (.project == $p or .project == $r or (.repo // "") == $r or .project == "(total)")))][0]
  | if . then "\(.project)\t\(.pct)\t\(.spent)\t\(.budget)" else empty end' "$OVER" 2>/dev/null)"
[[ -n "$hit" ]] || exit 0
IFS=$'\t' read -r key pct spent budget <<<"$hit"
now="$(date +%s)"
# Overrides: «<project> <until epoch>» per line, written by ws-telemetry budgets --override (audited there).
if awk -v p="$proj" -v r="${repo:-none}" -v k="$key" -v n="$now" '($1 == p || $1 == r || $1 == k || $1 == "*") && $2 > n { f = 1 } END { exit !f }' "$OVR" 2>/dev/null
then exit 0; fi
audit "budget $key $pct%"
printf 'BLOCKED: %s is at %s%% of its monthly budget ($%s of $%s) and budgets.conf has hard=1. ' "$key" "$pct" "$spent" "$budget" >&2
printf 'Stop here. To go on, the user runs «ws-telemetry budgets --override %s [hours]» in a terminal.\n' "$proj" >&2
exit 2
